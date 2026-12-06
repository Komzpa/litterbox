import QtQuick
import QtTest
import litterbox 1.0 as App

TestCase {
    name: "MailCardOpening"
    when: windowShown
    width: 700
    height: 800
    property url pagesDir: Qt.resolvedUrl("../pages/")

    ListModel {
        id: store
        property bool online: false
        property string offlineReason: ""
        property var cached: ({})
        property var batchRemovalIds: []
        property var operations: []
        signal mailBodyChanged(string cardId)
        signal mailBodyFailed(string cardId)
        function cachedMailBody(cardId) { return cached[cardId] || {} }
        function requestMailBody(cardId) {}
        function cardIds() { return Array.from({length: count}, (_, i) => get(i).cardId) }
        function pinnedCardIds() { return [] }
        function sourceLabel(card) { return card.source }
        function refresh() {}
        function enqueueOp(cardId, operation, args) {
            operations = operations.concat([{cardId: cardId, type: operation, args: args}])
            if (operation === "archive" || operation === "done" || operation === "snooze") {
                const removedIds = [cardId].concat(operation === "archive" ? batchRemovalIds : [])
                for (let i = 0; i < removedIds.length; ++i) {
                    const row = cardIds().indexOf(removedIds[i])
                    if (row >= 0) remove(row)
                }
            }
            return "fixture-operation"
        }
        function dismiss(cardId) { return enqueueOp(cardId, "done", {}) }
    }
    QtObject { id: api; property string baseUrl: ""; property string token: "" }
    QtObject {
        id: updater
        property bool supported: false
        property bool busy: false
        signal noUpdateAvailable()
        signal installConsentRequired()
        signal errorOccurred(string message)
        signal updateReady(string version, string sha256)
    }
    QtObject { id: timeRules; function display(value) { return value } }
    Component { id: inboxComponent; App.InboxView {} }

    function mailId(index) {
        return "43111111-1111-4111-8111-" + String(index + 1).padStart(12, "0")
    }
    function positionRow(list, index) {
        tryVerify(function() { list.forceLayout(); return list.itemAtIndex(0) !== null })
        wait(200)
        list.positionViewAtIndex(index, ListView.Beginning)
        tryVerify(function() { list.forceLayout(); return list.itemAtIndex(index) !== null })
        wait(200)
        list.positionViewAtIndex(index, ListView.Beginning)
        wait(100)
    }
    function populateStore(source, unreadIndex) {
        store.clear()
        store.operations = []
        store.cached = ({[mailId(8)]: {html: "<p>Hello <b>reader</b></p>"}})
        for (let i = 0; i < 40; ++i) {
            const id = mailId(i)
            const title = i < 14 ? "Message " + i : "Additional mail"
            store.append({cardId: id, title: title, section: "now", card: {
                id: id, title: title, source: source, section: "now", unread: i === unreadIndex, account_name: "fixture@example.test",
                received_at: new Date(Date.UTC(2026, 9, 20, 12, 0, 0) - i * 60000).toISOString(),
                summary: "Click this preview to read the message",
                snippet: "Click this preview to read the message", has_body: true,
                pinned_rank: null, bundle_id: "", important: false, timed: false,
                note: "", source_url: ""
            }})
        }
    }
    function init() { store.batchRemovalIds = []; populateStore("mail") }

    function test_nonMailSummaryOpensFullReader() {
        store.clear()
        const id = "research-result"
        const summary = "First paragraph <unsafe> & text.\n\nhttps://example.test/report\n\nLast paragraph remains readable."
        const card = {id: id, title: "Research", source: "research", source_kind: "research_result", section: "now", summary: summary, note: "Owner note <last>", source_url: "https://example.test/source", has_body: false, pinned_rank: null, bundle_id: "", timed: false}
        store.append({cardId: id, title: card.title, section: "now", card: card})
        const inbox = createTemporaryObject(inboxComponent, this, {store: store, api: api, updater: updater, timeRules: timeRules, width: 412, height: 915})
        verify(inbox); inbox.show()
        const list = findChild(inbox, "inboxList")
        tryVerify(function() { list.forceLayout(); return list.itemAtIndex(0) !== null })
        mouseClick(findChild(list.itemAtIndex(0), "openCard-" + id))
        tryCompare(inbox, "readerOpen", true)
        const page = inbox.mailDetailPage
        verify(page.documentHtml.indexOf("Last paragraph remains readable.") >= 0)
        verify(page.documentHtml.indexOf("&lt;unsafe&gt; &amp;") >= 0)
        verify(page.documentHtml.indexOf("Owner note &lt;last&gt;") >= 0)
        verify(page.documentHtml.indexOf('href="https://example.test/report"') >= 0)
        compare(page.sourceUrl, card.source_url)
        compare(store.operations.length, 0)
        inbox.close()
    }
    function test_nonMailCachedBodyKeepsSummaryAndLinks() {
        store.clear()
        const id = "research-with-body"
        const card = {id: id, title: "Research", source: "research", section: "now", summary: "Summary <full> ending", source_url: "https://example.test/source", has_body: true, pinned_rank: null, bundle_id: "", timed: false}
        store.cached = ({[id]: {html: '<p>Original <a href="https://example.test/attachment">link</a></p>'}})
        store.append({cardId: id, title: card.title, section: "now", card: card})
        const inbox = createTemporaryObject(inboxComponent, this, {store: store, api: api, updater: updater, timeRules: timeRules, width: 412, height: 915})
        verify(inbox); inbox.show()
        const list = findChild(inbox, "inboxList")
        tryVerify(function() { list.forceLayout(); return list.itemAtIndex(0) !== null })
        mouseClick(findChild(list.itemAtIndex(0), "openCard-" + id))
        tryCompare(inbox, "readerOpen", true)
        verify(inbox.mailDetailPage.documentHtml.indexOf("Summary &lt;full&gt; ending") >= 0)
        verify(inbox.mailDetailPage.documentHtml.indexOf('href="https://example.test/attachment"') >= 0)
        inbox.close()
    }
    function test_openUnreadQueuesMarkRead() {
        pagesDir = Qt.resolvedUrl("fixtures/unread-pages/")
        populateStore("mail", 8)
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules, width: 700, height: 800
        })
        verify(inbox)
        inbox.show()
        const list = findChild(inbox, "inboxList")
        tryCompare(list, "count", 40)
        positionRow(list, 8)
        const row = findChild(list.itemAtIndex(8), "openCard-" + mailId(8))
        verify(row)
        mouseClick(row)
        tryCompare(findChild(inbox, "pageStack"), "depth", 2)
        compare(store.operations.length, 1)
        compare(store.operations[0].cardId, mailId(8))
        compare(store.operations[0].type, "gmail.mark_read")
        inbox.close()
        pagesDir = Qt.resolvedUrl("../pages/")
    }
    function test_previewOpensMailAndBackPreservesScroll() {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: 700, height: 800
        })
        verify(inbox)
        inbox.show()
        const list = findChild(inbox, "inboxList")
        tryCompare(list, "count", 40)
        positionRow(list, 8)
        const before = list.contentY
        verify(before > 0)
        const row = list.itemAtIndex(8)
        verify(row)
        const summary = findChild(row, "mailSnippet-" + mailId(8))
        verify(summary && summary.visible)
        mouseClick(summary, summary.width / 2, summary.height / 2)
        const stack = findChild(inbox, "pageStack")
        tryCompare(stack, "depth", 2)
        tryCompare(inbox.mailDetailPage, "html", "<p>Hello <b>reader</b></p>")
        compare(store.operations, [])
        tryCompare(stack, "busy", false)
        // StackView.Immediate updates depth before hiding the inbox header has
        // polished the reader's app-bar coordinates. busy === false is not a frame.
        verify(waitForPolish(inbox), "Reader layout must settle before clicking Back")
        verify(waitForRendering(inbox.mailDetailPage), "The real reader must render before clicking Back")
        const back = findChild(inbox.mailDetailPage, "backToInbox")
        verify(back)
        verify(back.width >= 48 && back.height >= 48)
        mouseClick(back)
        tryCompare(stack, "depth", 1)
        tryCompare(stack, "busy", false)
        compare(list.contentY, before)
        compare(list.itemAtIndex(8).cardId, mailId(8))
        inbox.close()
    }
    function test_escapeAndMouseBackRestoreInboxPosition_data() {
        return [{tag: "escape", action: "escape"},
                {tag: "mouse-back", action: "back"}]
    }

    function test_escapeAndMouseBackRestoreInboxPosition(row) {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: 700, height: 800
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        tryCompare(list, "count", 40)
        positionRow(list, 8)
        const before = list.contentY - list.originY
        verify(before > 0)

        const preview = findChild(list.itemAtIndex(8), "mailSnippet-" + mailId(8))
        verify(preview)
        mouseClick(preview, preview.width / 2, preview.height / 2)
        const stack = findChild(inbox, "pageStack")
        tryCompare(stack, "depth", 2)
        tryCompare(inbox.mailDetailPage, "html", "<p>Hello <b>reader</b></p>")

        if (row.action === "escape") {
            inbox.mailDetailPage.forceActiveFocus()
            keyClick(Qt.Key_Escape)
        } else {
            mouseClick(inbox.contentItem, inbox.width / 2, inbox.height / 2, Qt.BackButton)
        }
        tryCompare(stack, "depth", 1)
        tryCompare(list, "contentY", list.originY + before)
        compare(list.itemAtIndex(8).cardId, mailId(8))
        compare(store.operations, [])
        inbox.close()
    }
    function test_narrowDesktopBackClosesReaderWithoutArchive() {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: 598, height: 900
        })
        verify(inbox)
        inbox.show()
        const list = findChild(inbox, "inboxList")
        tryCompare(list, "count", 40)
        positionRow(list, 0)
        const row = findChild(list.itemAtIndex(0), "openCard-" + mailId(0))
        verify(row)
        mouseClick(row)
        const stack = findChild(inbox, "pageStack")
        tryCompare(stack, "depth", 2)
        compare(inbox.readerOpen, true)
        mouseClick(inbox.contentItem, inbox.width / 2, inbox.height / 2, Qt.BackButton)
        tryCompare(stack, "depth", 1)
        tryCompare(inbox, "readerOpen", false)
        compare(inbox.selectedCardId, mailId(0))
        compare(store.operations, [])
        inbox.close()
    }

    function test_keyboardOpensAndClosesMail() {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: 700, height: 800
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        positionRow(list, 0)
        const card = findChild(list.itemAtIndex(0), "openCard-" + mailId(0))
        verify(card)
        list.forceActiveFocus()
        for (let i = 0; i < 20 && !card.activeFocus; ++i)
            keyClick(Qt.Key_Tab)
        tryVerify(function() { return card.activeFocus })
        keyClick(Qt.Key_Return)
        const stack = findChild(inbox, "pageStack")
        tryCompare(stack, "depth", 2)
        keyClick(Qt.Key_Escape)
        tryCompare(stack, "depth", 1)
        compare(store.operations, [])
        inbox.close()
    }


    function test_actionReturnsToSameInboxOffset_data() {
        return [{tag: "archive-button", action: "archive"},
                {tag: "archive-key", action: "key"},
                {tag: "snooze", action: "snooze"},
                {tag: "done-body", action: "done"}]
    }

    function test_actionReturnsToSameInboxOffset(row) {
        if (row.action === "done")
            populateStore("manual")
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: 700, height: 800
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        tryCompare(list, "count", 40)
        positionRow(list, 6)
        const before = list.contentY - list.originY
        const anchorY = list.itemAtIndex(6).mapToItem(list, 0, 0).y
        verify(before > 0)
        const preview = findChild(list.itemAtIndex(8), "openCard-" + mailId(8))
        verify(preview)
        mouseClick(preview, preview.width / 2, preview.height / 2)
        const stack = findChild(inbox, "pageStack")
        tryCompare(stack, "depth", 2)
        tryCompare(stack, "busy", false)
        verify(waitForPolish(inbox), "Reader layout must settle before clicking a primary action")
        verify(waitForRendering(inbox.mailDetailPage), "The real reader must render before pointer delivery")
        const archive = findChild(inbox.mailDetailPage, "archiveMail")
        verify(archive && archive.visible, "Archive must be available while reading")
        if (row.action === "key") {
            archive.forceActiveFocus()
            keyClick(Qt.Key_E)
        } else if (row.action === "snooze") {
            const actions = findChild(inbox.mailDetailPage, "mailActions")
            verify(actions)
            actions.chooseSnoozeDateTime()
            const menu = actions.snoozeMenu()
            tryVerify(function() { return menu.visible })
            verify(findChild(actions, "snoozePreset-hour").visible)
            verify(findChild(actions, "snoozeCustom").visible)
            menu.close()
            actions.openCustomSnooze()
            const picker = actions.snoozePicker()
            tryVerify(function() { return picker.visible })
            const daySpin = findChild(actions, "snoozeDay")
            verify(daySpin)
            daySpin.forceActiveFocus()
            tryVerify(function() { return daySpin.activeFocus })
            keyClick(Qt.Key_E)
            compare(store.operations, [], "Typing in a dialog must not archive")
            picker.reject()
            compare(store.operations, [], "Cancelling custom snooze must not enqueue")
            compare(stack.depth, 2)
            const tomorrow = new Date(Date.now() + 86400000)
            verify(actions.captureSnooze(actions.localDateTime(tomorrow)))
        } else {
            mouseClick(archive)
        }
        // Local Archive continues to the next presented mail instead of closing;
        // only the non-continuing actions still end with the inbox showing.
        if (row.action === "snooze" || row.action === "done")
            tryCompare(stack, "depth", 1)
        tryCompare(stack, "busy", false)
        compare(list.contentY - list.originY, before)
        compare(Math.round(list.itemAtIndex(6).mapToItem(list, 0, 0).y), Math.round(anchorY))
        verify(store.cardIds().indexOf(mailId(8)) < 0)
        compare(store.operations.length, 1)
        compare(store.operations[0].type, row.action === "snooze" || row.action === "done" ? row.action : "archive")
        compare(store.operations[0].cardId, mailId(8))
        inbox.close()
    }

    // The reader's own Archive continues with the next presented, openable
    // card. The presented (filtered, bundle-visible) order decides, never the
    // backing CardStore order, and continuation never goes backwards or wraps.
    function test_localArchiveContinuesToNextPresentedReader_data() {
        return [{tag: "middle", opened: 8, openedPresented: 8, expected: 9},
                {tag: "middle-phone-412", opened: 8, openedPresented: 8, expected: 9, width: 412},
                {tag: "middle-phone-480", opened: 8, openedPresented: 8, expected: 9, width: 480},
                {tag: "filtered-not-backing-order", opened: 10, openedPresented: 1, expected: 11, search: "Message 1", rejected: 2},
                {tag: "batch-removal-skips-removed-candidates", opened: 8, openedPresented: 8, expected: 11, batchRemovalIds: [9, 10]},
                {tag: "end", opened: 39, openedPresented: 39, expected: -1}]
    }

    function test_localArchiveContinuesToNextPresentedReader(row) {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: row.width || 700, height: 915
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        const stack = findChild(inbox, "pageStack")
        if (row.search) {
            mouseClick(findChild(inbox, "toggleSearch"))
            const search = findChild(inbox, "inboxSearch")
            verify(search && findChild(inbox, "inboxSearchRow").visible)
            search.text = row.search
            search.textEdited()
            tryVerify(function() { list.forceLayout(); return list.count > 0 && list.count < 40 })
            compare(list.count, 5, "Message 1 must present exactly five matching rows")
            compare([0, 1, 2, 3, 4].map(function(index) { return list.itemAtIndex(index).cardId }),
                    [1, 10, 11, 12, 13].map(mailId),
                    "filtered rows must retain the exact presentation order")
            verify(list.itemAtIndex(1).cardId !== mailId(row.rejected),
                   "the excluded backing-order neighbour must not be presented")
        }
        positionRow(list, row.openedPresented)
        const opener = findChild(list.itemAtIndex(row.openedPresented), "openCard-" + mailId(row.opened))
        verify(opener)
        if (row.batchRemovalIds)
            store.batchRemovalIds = row.batchRemovalIds.map(function(index) { return mailId(index) })
        mouseClick(opener)
        tryCompare(inbox, "readerOpen", true)
        tryCompare(inbox, "selectedCardId", mailId(row.opened))
        tryCompare(stack, "busy", false)
        verify(waitForPolish(inbox), "Reader layout must settle before archiving")
        const reader = inbox.mailDetailPage
        verify(reader)
        verify(waitForRendering(reader), "The real reader must render before pointer delivery")
        const archive = findChild(reader, "archiveMail")
        verify(archive && archive.visible, "Archive must be available while reading")
        verify(archive.width >= 48 && archive.height >= 48, "direct Archive must retain its phone pointer target")
        if (row.width) {
            const bar = findChild(reader, "mailAppBar")
            verify(bar.height < 64, "phone Archive must remain in the slim reader header")
            const box = archive.mapToItem(bar, 0, 0)
            verify(box.x >= 0 && box.y >= 0 && box.x + archive.width <= bar.width &&
                box.y + archive.height <= bar.height, "direct Archive must not leave the phone viewport")
        }
        mouseClick(archive)
        compare(store.operations.length, 1)
        compare(store.operations[0].type, "archive")
        compare(store.operations[0].cardId, mailId(row.opened))
        verify(store.cardIds().indexOf(mailId(row.opened)) < 0)
        if (row.expected < 0) {
            // End of the presented list: close normally, never wrap to the top.
            tryCompare(inbox, "readerOpen", false)
            tryCompare(stack, "depth", 1)
            inbox.close()
            return
        }
        tryCompare(inbox, "readerOpen", true)
        tryCompare(inbox, "selectedCardId", mailId(row.expected))
        tryCompare(reader, "cardId", mailId(row.expected))
        if (row.rejected !== undefined)
            verify(inbox.selectedCardId !== mailId(row.rejected),
                   "continuation must follow the presented rows, not the backing CardStore order")
        // The continued card takes the selection highlight in the list.
        tryVerify(function() {
            for (let i = 0; i < list.count; ++i) {
                const item = list.itemAtIndex(i)
                if (!item || item.cardId !== mailId(row.expected)) continue
                const frame = findChild(item, "inboxCard")
                return frame !== null && frame.background.border.width >= 2
            }
            return false
        })
        inbox.close()
    }

    function test_backRestoresExactCardPosition_data() {
        return [{tag: "w1440", width: 1440},
                {tag: "w598", width: 598}]
    }
    function test_backRestoresExactCardPosition(row) {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: row.width, height: 900
        })
        verify(inbox)
        inbox.show()
        const list = findChild(inbox, "inboxList")
        tryCompare(list, "count", 40)
        positionRow(list, 6)
        verify(list.contentY - list.originY > 0)
        // The reflow inserts a row above the opened card, so index lookups are
        // stale afterwards; track the card by id throughout.
        function rowOf(cardId) {
            for (let i = 0; i < list.count; ++i) {
                const item = list.itemAtIndex(i)
                if (item && item.cardId === cardId) return item
            }
            return null
        }
        const openedCard = rowOf(mailId(8))
        verify(openedCard)
        const beforeY = openedCard.mapToItem(list, 0, 0).y
        const preview = findChild(openedCard, "openCard-" + mailId(8))
        verify(preview)
        mouseClick(preview, preview.width / 2, preview.height / 2)
        const stack = findChild(inbox, "pageStack")
        tryCompare(inbox, "readerOpen", true)
        compare(stack.depth, inbox.desktopReader ? 1 : 2)
        tryCompare(stack, "busy", false)
        // The inbox reflows while the mail is open: a new row arrives above the
        // opened card (a refresh can also re-estimate row heights), which
        // invalidates the raw contentY that the old Back path restored.
        store.insert(0, {cardId: mailId(40), title: "Message reflow", section: "now", card: {
            id: mailId(40), title: "Message reflow", source: "mail", section: "now", account_name: "fixture@example.test",
            summary: "Arrived while reading", snippet: "Arrived while reading", has_body: true,
            pinned_rank: null, bundle_id: "", important: false, timed: false,
            note: "", source_url: ""
        }})
        tryCompare(list, "count", 41, 2000, "the inbox must relayout while the mail is open")
        const back = findChild(inbox.mailDetailPage, "backToInbox")
        verify(back)
        mouseClick(back)
        tryCompare(stack, "depth", 1)
        tryCompare(inbox, "readerOpen", false)
        tryCompare(stack, "busy", false)
        wait(200)
        list.forceLayout()
        const restoredCard = rowOf(mailId(8))
        verify(restoredCard)
        const afterY = restoredCard.mapToItem(list, 0, 0).y
        verify(afterY === beforeY,
               "Back must restore the opened card within 0 px: before=" + beforeY + " after=" + afterY)
        compare(store.operations, [])
        inbox.close()
    }

    function test_bodylessCardDoesNotOpenEmptyDetail() {
        store.clear()
        store.append({cardId: mailId(41), title: "Plain task", section: "now", card: {
            id: mailId(41), title: "Plain task", source: "manual", section: "now", has_body: false,
            pinned_rank: null, bundle_id: "", important: false, timed: false,
            summary: "", note: "", account_name: "", source_url: ""
        }})
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules
        })
        verify(inbox)
        inbox.show()
        const list = findChild(inbox, "inboxList")
        list.forceLayout()
        const row = list.itemAtIndex(0)
        verify(row)
        mouseClick(row, row.width / 2, row.height / 2)
        compare(findChild(inbox, "pageStack").depth, 1)
        inbox.close()
    }
    function test_desktopSplitSelectionResizeNarrowBackAndArchiveClosure() {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: 1480, height: 900
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        const split = findChild(inbox, "inboxSplit")
        const rail = findChild(inbox, "desktopNavigation")
        const stack = findChild(inbox, "pageStack")
        const reader = findChild(inbox, "desktopReaderHost")
        tryVerify(function() { list.forceLayout(); return list.itemAtIndex(0) !== null && reader.visible })
        verify(split.orientation === Qt.Horizontal)
        verify(rail.visible && reader.visible && reader.width >= 520)
        positionRow(list, 8)
        const anchorY = list.itemAtIndex(8).mapToItem(list, 0, 0).y
        const selected = findChild(list.itemAtIndex(8), "openCard-" + mailId(8))
        mouseClick(selected)
        tryCompare(inbox, "selectedCardId", mailId(8))
        tryVerify(function() { return inbox.mailDetailPage && inbox.mailDetailPage.visible })
        compare(store.operations, [])
        const retainedReader = inbox.mailDetailPage
        compare(retainedReader.embeddedMode, true)
        verify(typeof retainedReader.requestClose === "function")
        const selectedFrame = findChild(list.itemAtIndex(8), "inboxCard")
        verify(selectedFrame.background.border.width >= 2,
               "selected cached card must be visibly highlighted beside reader")
        inbox.width = 1320
        wait(150)
        verify(reader.visible)
        compare(Math.round(list.itemAtIndex(8).mapToItem(list, 0, 0).y), Math.round(anchorY))
        inbox.width = 1180
        tryVerify(function() { return !reader.visible && stack.depth === 2 })
        compare(inbox.mailDetailPage, retainedReader)
        compare(retainedReader.embeddedMode, false)
        const back = findChild(retainedReader, "backToInbox")
        verify(back)
        mouseClick(back)
        tryCompare(stack, "depth", 1)
        compare(inbox.selectedCardId, mailId(8))
        compare(Math.round(list.itemAtIndex(8).mapToItem(list, 0, 0).y), Math.round(anchorY))
        compare(store.operations, [])
        inbox.width = 1480
        wait(150)
        tryVerify(function() { return reader.visible && !inbox.mailDetailPage.visible })
        compare(inbox.readerOpen, false, "Back must stay closed when the desktop pane returns")
        compare(Math.round(list.itemAtIndex(8).mapToItem(list, 0, 0).y), Math.round(anchorY))
        mouseClick(findChild(list.itemAtIndex(8), "openCard-" + mailId(8)))
        tryCompare(inbox, "readerOpen", true)
        compare(inbox.mailDetailPage, retainedReader)
        compare(retainedReader.embeddedMode, true)
        compare(retainedReader.opacity, 1)
        compare(retainedReader.scale, 1)
        mouseClick(findChild(retainedReader, "backToInbox"))
        tryCompare(inbox, "readerOpen", false)
        tryCompare(retainedReader, "visible", false)
        compare(inbox.selectedCardId, mailId(8))
        compare(store.operations, [], "embedded Back callback must close without archiving")
        mouseClick(findChild(list.itemAtIndex(8), "openCard-" + mailId(8)))
        tryCompare(inbox, "readerOpen", true)
        compare(inbox.mailDetailPage, retainedReader)
        store.remove(store.cardIds().indexOf(mailId(13)))
        tryCompare(list, "count", 39)
        compare(inbox.readerOpen, true, "removing a different card must retain the selected reader")
        compare(retainedReader.visible, true)
        compare(store.operations, [])
        // A remote archive/snapshot removes a selected card from the store;
        // it must not be implemented by invoking the local archive action.
        store.remove(store.cardIds().indexOf(mailId(8)))
        tryCompare(list, "count", 38)
        tryCompare(inbox, "readerOpen", false)
        tryCompare(retainedReader, "visible", false)
        compare(inbox.mailDetailPage, retainedReader)
        compare(stack.depth, 1)
        compare(store.operations, [], "external selected-card removal must not enqueue archive")
        inbox.close()
    }
    function test_altLeftRoutesBackWhenFocusIsOutsideStack() {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules, width: 700, height: 800
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        positionRow(list, 8)
        const opener = findChild(list.itemAtIndex(8), "openCard-" + mailId(8))
        mouseClick(opener)
        const stack = findChild(inbox, "pageStack")
        tryCompare(stack, "depth", 2)
        findChild(inbox, "addCardButton").forceActiveFocus()
        tryVerify(function() { return findChild(inbox, "addCardButton").activeFocus })
        keyClick(Qt.Key_Left, Qt.AltModifier)
        tryCompare(stack, "depth", 1)
        compare(store.operations, [])
        inbox.close()
    }
    function test_searchFiltersWithoutReorderingAndClearRestoresAnchor() {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules, width: 700, height: 800
        })
        verify(inbox)
        inbox.show()
        const list = findChild(inbox, "inboxList")
        const ids = store.cardIds()
        positionRow(list, 8)
        const anchor = list.itemAtIndex(8).mapToItem(list, 0, 0).y
        mouseClick(findChild(inbox, "toggleSearch"))
        const search = findChild(inbox, "inboxSearch")
        verify(search && findChild(inbox, "inboxSearchRow").visible)
        search.text = "Message 3"
        search.textEdited()
        tryVerify(function() { list.forceLayout(); return list.count > 0 && list.count < ids.length })
        const matches = []
        for (let i = 0; i < list.count; ++i) matches.push(list.itemAtIndex(i).cardId)
        compare(matches, [mailId(3), mailId(13)])
        compare(store.cardIds(), ids, "search must not mutate underlying CardStore order")
        const clear = findChild(inbox, "clearInboxSearch")
        verify(clear.enabled)
        mouseClick(clear)
        tryCompare(list, "count", ids.length)
        compare(store.cardIds(), ids)
        compare(Math.round(list.itemAtIndex(8).mapToItem(list, 0, 0).y), Math.round(anchor))
        inbox.close()
    }
    function test_realPopupsProtectRetainedReaderAndArchiveShortcut_data() {
        return ["drawer", "header", "note", "create", "actions", "snooze"].map(
            popup => ({tag: popup, popup: popup}))
    }

    function test_realPopupsProtectRetainedReaderAndArchiveShortcut(data) {
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules,
            width: 1440, height: 900
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        positionRow(list, 8)
        mouseClick(findChild(list.itemAtIndex(8), "openCard-" + mailId(8)))
        tryCompare(inbox, "readerOpen", true)
        const reader = inbox.mailDetailPage
        const actions = findChild(reader, "mailActions")
        let body = null
        tryVerify(function() { body = findChild(reader, "body"); return body !== null && body.visible })
        const document = reader.html
        verify(document.length > 0)
        compare(store.operations, [])
        // The ambient Controls overlay exists even with no popup. The actual
        // document must be readable before opening any of these real controls.
        verify(body.parent.visible)
        let popup = null
        if (data.popup === "drawer") {
            popup = findChild(inbox, "navigationDrawer")
            popup.open()
        } else if (data.popup === "header") {
            mouseClick(findChild(inbox, "inboxCommands"))
            popup = findChild(inbox, "headerMenu")
        } else if (data.popup === "note") {
            actions.noteRequested()
        } else if (data.popup === "create") {
            mouseClick(findChild(inbox, "addCardButton"))
            popup = findChild(inbox, "createDialog")
        } else if (data.popup === "actions") {
            mouseClick(actions)
            popup = actions.actionSheetItem()
        } else {
            actions.chooseSnoozeDateTime()
            popup = actions.snoozeDialogItem()
        }
        if (data.popup === "note")
            tryCompare(inbox, "actualPopupsVisible", true)
        else
            tryCompare(popup, "visible", true)
        // A native Android WebView must yield to the Qt popup, not unload.
        // Desktop WebEngine stays in the scene underneath the modal surface.
        tryCompare(body.parent, "visible", Qt.platform.os !== "android")
        keyClick(Qt.Key_E)
        compare(store.operations, [], "E must not archive while a real popup is open")
        compare(inbox.readerOpen, true)
        compare(inbox.mailDetailPage, reader)
        compare(findChild(reader, "body"), body, "Popup must not replace the document")
        compare(reader.html, document)
        if (data.popup === "note")
            mouseClick(findChild(inbox, "noteCancelButton"))
        else
            popup.close()
        tryCompare(inbox, "actualPopupsVisible", false)
        tryCompare(reader, "actualPopupsVisible", false)
        tryVerify(function() { return body.parent.visible && body.visible })
        compare(inbox.mailDetailPage, reader)
        compare(findChild(reader, "body"), body)
        compare(reader.html, document)
        findChild(reader, "archiveMail").forceActiveFocus()
        keyClick(Qt.Key_E)
        compare(store.operations.length, 1, "E must resume after the popup closes")
        compare(store.operations[0].type, "archive")
        compare(store.operations[0].cardId, mailId(8))
        inbox.close()
    }
    function test_retainedReaderKeepsFullOpacityAfterStackViewPop() {
        store.cached = ({
            [mailId(8)]: {html: "<p>Hello <b>reader</b></p>"},
            [mailId(9)]: {html: "<p>Second <b>reader</b></p>"}
        })
        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules, width: 1480, height: 900
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        const stack = findChild(inbox, "pageStack")
        const reader = findChild(inbox, "desktopReaderHost")
        positionRow(list, 8)
        mouseClick(findChild(list.itemAtIndex(8), "openCard-" + mailId(8)))
        tryCompare(inbox, "readerOpen", true)
        const retainedReader = inbox.mailDetailPage
        verify(retainedReader)
        tryVerify(function() { return retainedReader.visible && retainedReader.parent === reader })
        compare(retainedReader.opacity, 1)

        // Narrow -> wide while reader stays open (the display-sleep / resize case).
        inbox.width = 800
        tryVerify(function() { return !reader.visible && stack.depth === 2 && stack.currentItem === retainedReader })
        inbox.width = 1480
        tryVerify(function() { return reader.visible && stack.depth === 1 && retainedReader.parent === reader })
        compare(inbox.readerOpen, true)
        compare(retainedReader.visible, true)
        compare(retainedReader.opacity, 1)
        compare(retainedReader.scale, 1)
        compare(retainedReader.x, 0)
        compare(retainedReader.y, 0)
        verify(retainedReader.width >= 520)

        // Narrow -> Back (closeReader) -> wide -> open a second card.
        inbox.width = 800
        tryVerify(function() { return !reader.visible && stack.depth === 2 })
        mouseClick(findChild(retainedReader, "backToInbox"))
        tryCompare(stack, "depth", 1)
        inbox.width = 1480
        tryCompare(reader, "visible", true)
        list.positionViewAtIndex(9, ListView.Beginning)
        tryVerify(function() { list.forceLayout(); return list.itemAtIndex(9) !== null })
        mouseClick(findChild(list.itemAtIndex(9), "openCard-" + mailId(9)))
        tryCompare(inbox, "selectedCardId", mailId(9))
        compare(inbox.readerOpen, true)
        compare(retainedReader.visible, true)
        compare(retainedReader.opacity, 1)
        compare(retainedReader.x, 0)
        compare(retainedReader.y, 0)

        // Narrow -> navigateTo another page -> back to Inbox -> wide -> open card.
        inbox.width = 800
        tryVerify(function() { return !reader.visible && stack.depth === 2 })
        inbox.navigateTo("GmailAccountsPage")
        tryCompare(stack, "depth", 2)
        inbox.navigateTo("")
        tryCompare(stack, "depth", 1)
        inbox.width = 1480
        tryCompare(reader, "visible", true)
        list.positionViewAtIndex(8, ListView.Beginning)
        tryVerify(function() { list.forceLayout(); return list.itemAtIndex(8) !== null })
        mouseClick(findChild(list.itemAtIndex(8), "openCard-" + mailId(8)))
        tryCompare(inbox, "selectedCardId", mailId(8))
        compare(inbox.readerOpen, true)
        compare(retainedReader.visible, true)
        compare(retainedReader.opacity, 1)
        compare(retainedReader.x, 0)
        compare(retainedReader.y, 0)
        inbox.close()
    }

    function test_archiveContinuationNeverEmitsHybridDocument() {
        store.clear()
        store.operations = []
        const cardA = "43111111-1111-4111-8111-000000000101"
        const cardB = "43111111-1111-4111-8111-000000000102"
        const cardC = "43111111-1111-4111-8111-000000000103"
        store.cached = ({
            [cardA]: {html: "<p>Meet dot from ChatGPT</p>"},
            [cardB]: {html: "<p>Allowed origins patch</p>"}
        })
        store.append({cardId: cardA, title: "Wrap up with dot", section: "now", card: {
            id: cardA, title: "Wrap up with dot", source: "mail", section: "now", unread: false,
            account_name: "darafei@sunbim.io", sender_name: "ChatGPT", sender_address: "noreply@email.openai.com",
            received_at: "2026-12-05T22:10:00Z", summary: "OpenAI dot", snippet: "OpenAI dot",
            has_body: true, pinned_rank: null, bundle_id: "", important: false, timed: false, note: "", source_url: ""
        }})
        store.append({cardId: cardB, title: "Re: [mvo5/unattended-upgrades] PR #477", section: "now", card: {
            id: cardB, title: "Re: [mvo5/unattended-upgrades] PR #477", source: "mail", section: "now", unread: false,
            account_name: "komzpa@gmail.com", sender_name: "Michael Vogt", sender_address: "notifications@github.com",
            received_at: "2026-12-05T13:46:00Z", summary: "Allowed origins", snippet: "Allowed origins",
            has_body: true, pinned_rank: null, bundle_id: "", important: false, timed: false, note: "", source_url: ""
        }})
        store.append({cardId: cardC, title: "Uncached next message", section: "now", card: {
            id: cardC, title: "Uncached next message", source: "mail", section: "now", unread: false,
            account_name: "komzpa@gmail.com", sender_name: "Sender C", sender_address: "c@example.test",
            received_at: "2026-12-05T12:00:00Z", summary: "Summary C", snippet: "Summary C",
            has_body: true, pinned_rank: null, bundle_id: "", important: false, timed: false, note: "", source_url: ""
        }})

        const inbox = createTemporaryObject(inboxComponent, this, {
            store: store, api: api, updater: updater, timeRules: timeRules, width: 412, height: 915
        })
        verify(inbox)
        inbox.show()
        inbox.requestActivate()
        tryCompare(inbox, "active", true)
        const list = findChild(inbox, "inboxList")
        const stack = findChild(inbox, "pageStack")
        positionRow(list, 0)
        mouseClick(findChild(list.itemAtIndex(0), "openCard-" + cardA))
        tryCompare(inbox, "readerOpen", true)
        tryCompare(stack, "depth", 2)
        tryCompare(stack, "busy", false)
        const reader = inbox.mailDetailPage
        verify(reader)
        verify(waitForPolish(inbox))
        verify(waitForRendering(reader))

        const seenDocs = []
        reader.onDocumentHtmlChanged.connect(function() { seenDocs.push(reader.documentHtml) })

        // Archive Card A -> continues onto cached Card B.
        mouseClick(findChild(reader, "archiveMail"))
        tryCompare(reader, "cardId", cardB)
        tryVerify(function() { return reader.documentHtml.indexOf("Allowed origins patch") >= 0 })
        for (const doc of seenDocs) {
            if (!doc) continue
            verify(!(doc.indexOf("PR #477") >= 0 && doc.indexOf("darafei@sunbim.io") >= 0),
                "Hybrid document mixed Card B title with Card A account: " + doc)
            verify(!(doc.indexOf("PR #477") >= 0 && doc.indexOf("Meet dot from ChatGPT") >= 0),
                "Hybrid document mixed Card B title with Card A body: " + doc)
        }

        // Archive Card B -> continues onto uncached Card C: must clear documentHtml immediately.
        seenDocs.length = 0
        verify(waitForPolish(inbox))
        verify(waitForRendering(reader))
        mouseClick(findChild(reader, "archiveMail"))
        tryCompare(reader, "cardId", cardC)
        compare(reader.documentHtml, "")
        for (const doc of seenDocs) {
            verify(doc === "", "Uncached continuation must clear stale document, got: " + doc)
        }

        // Simulate asynchronous body arrival for Card C.
        store.cached = Object.assign({}, store.cached, {[cardC]: {html: "<p>Body for C arrived</p>"}})
        store.mailBodyChanged(cardC)
        tryVerify(function() { return reader.documentHtml.indexOf("Body for C arrived") >= 0 })
        verify(reader.documentHtml.indexOf("Uncached next message") >= 0)
        verify(reader.documentHtml.indexOf("Allowed origins patch") < 0)
        inbox.close()
    }
}
