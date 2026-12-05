import QtQuick
import QtQml.Models
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import litterbox 1.0 as Litterbox
import "BundlePresentation.js" as BundlePresentation

ApplicationWindow {
    id: window
    visible: true
    width: Qt.platform.os === "android" ? 520 : 1280
    height: Qt.platform.os === "android" ? 800 : 900
    title: "Litterbox"
    font: window.themeFont
    // Sol V5 owns a light content surface, independent of the host's color scheme.
    // Set both Controls and Kirigami colors: neither may inherit dark-theme ink
    // while the other paints the approved white cards and header.
    // Read the platform font once: Kirigami.Theme.defaultFont inside a row
    // creates a Theme attached object per item, ~0.2 ms each, which made
    // every new dense inbox row expensive (scroll collapse regression).
    // Writable only so the QML oracle can exercise Android's exact scale path on xcb.
    property real systemFontScale: Qt.platform.os === "android" && typeof androidFontScale !== "undefined" ? androidFontScale : 1
    property font themeFont: scaledTheme.font
    FontMetrics {
        id: scaledTheme
        font: Kirigami.Theme.defaultFont
    }
    // Assign directly: Qt.font({...}) can truncate fractional point sizes.
    Binding {
        target: scaledTheme
        property: "font.pointSize"
        value: Kirigami.Theme.defaultFont.pointSize * window.systemFontScale
    }
    readonly property real fontScaleFactor: themeFont.pointSize / Kirigami.Theme.defaultFont.pointSize
    // Phone text uses a readable 16dp body floor, still multiplied by Android's scale.
    // Density changes spacing, never the legibility of sender/preview/status text.
    readonly property real phoneBodyPointSize: Math.max(themeFont.pointSize, 12 * fontScaleFactor)
    readonly property bool phoneTypography: width < 640
    readonly property real titlePointSize: (phoneTypography ? phoneBodyPointSize : themeFont.pointSize) * 1.10
    readonly property real bodyPointSize: phoneTypography ? phoneBodyPointSize
        : compactInbox ? themeFont.pointSize - fontScaleFactor : themeFont.pointSize
    readonly property real metaPointSize: phoneTypography ? phoneBodyPointSize - fontScaleFactor
        : compactInbox ? themeFont.pointSize - 2 * fontScaleFactor : themeFont.pointSize
    readonly property color themeHighlight: Kirigami.Theme.highlightColor
    readonly property color ink: "#263b3a"
    readonly property color mutedInk: "#586d70"
    readonly property color surface: "#ffffff"
    readonly property color canvas: "#f3f7f6"
    readonly property color accent: "#397d73"
    // 48 dp tap floor in item px. Android AX reports a box one device px short of its painted size, so Android adds one px above ceil(48 dp).
    readonly property real tapTarget: (Math.ceil(48 * Screen.devicePixelRatio) + (Qt.platform.os === "android" ? 1 : 0)) / Screen.devicePixelRatio
    readonly property bool desktopNavigation: width >= 900
    readonly property bool desktopReader: width >= Math.max(1220, Kirigami.Units.gridUnit * 70)
    readonly property bool compactInbox: inboxList.width < 640
    property string selectedCardId: ""
    property bool readerOpen: false
    property bool relocatingReader: false
    onDesktopReaderChanged: Qt.callLater(placeReader)
    property bool compactDensity: true
    property bool searchShown: false
    property bool focusSearchAfterDrawerClose: false
    property string searchQuery: ""
    readonly property bool searching: searchQuery.trim().length > 0
    property bool wasSearching: false
    property var searchAnchor: null
    property real searchScrollPosition: 0
    property var searchCollapsedBundles: ({})
    property bool inboxReady: false
    property var dateStarts: ({})
    readonly property string activeLocation: {
        const name = stack.currentItem ? stack.currentItem.objectName : ""
        if (name === "gmailAccountsPage") return qsTr("Accounts")
        if (name === "agentThreadsPage" || name === "agentChatPage") return qsTr("Agents")
        if (name === "settingsPage") return qsTr("Settings")
        return stack.depth === 1 || stack.currentItem === mailDetailPage ? qsTr("Inbox") : (stack.currentItem.title || qsTr("Inbox"))
    }
    FontMetrics { id: inboxFontMetrics; font: window.themeFont }
    readonly property bool largeText: inboxFontMetrics.height > 24
    onCompactDensityChanged: {
        if (!inboxReady || !bundleModel) return
        const anchor = bundleModel.captureAnchor()
        Qt.callLater(function() {
            if (bundleModel) bundleModel.restoreAnchor(anchor, bundleModel.rows)
        })
    }
    // Let the derived searching binding settle before filtering or restoring its anchor.
    onSearchQueryChanged: Qt.callLater(applyInboxSearch)
    function applyInboxSearch() {
        if (!inboxReady || !bundleModel) return
        if (searching && !wasSearching) {
            searchAnchor = bundleModel.captureAnchor()
            searchScrollPosition = inboxList.contentY - inboxList.originY
        }
        searchCollapsedBundles = ({})
        bundleModel.rebuildPresentation(false)
        if (!searching && wasSearching) {
            if (!bundleModel.restoreAnchor(searchAnchor, bundleModel.rows))
                inboxList.contentY = inboxList.originY + searchScrollPosition
        } else if (searching) inboxList.positionViewAtBeginning()
        wasSearching = searching
    }
    function matchesSearch(entry) {
        const card = entry.card
        const text = [entry.title, card.snippet, card.summary, card.note, card.sender_name,
            card.sender_address, card.account_name, cardKindLabel(card), card.bundle_id ? bundleTitle(card) : ""].join(" ").toLocaleLowerCase()
        return searchQuery.trim().toLocaleLowerCase().split(/\s+/).every(word => text.indexOf(word) >= 0)
    }
    function dateLandmark(card) {
        const stamp = card.received_at || (card.timed ? card.at : "")
        if (!stamp) return ""
        const date = new Date(stamp)
        if (isNaN(date.getTime())) return ""
        const today = new Date()
        today.setHours(0, 0, 0, 0)
        const yesterday = new Date(today)
        yesterday.setDate(yesterday.getDate() - 1)
        if (date >= today) return date < new Date(today.getFullYear(), today.getMonth(), today.getDate() + 1) ? qsTr("Today") : qsTr("Upcoming")
        return date >= yesterday ? qsTr("Yesterday") : qsTr("Earlier")
    }
    function navigateTo(name) {
        navigationDrawer.close()
        if (stack.depth > 1) {
            const hadReaderOnStack = mailDetailPage && mailDetailPage.parent === stack
            if (stack.currentItem === mailDetailPage) readerOpen = false
            stack.pop(null, StackView.Immediate)
            if (hadReaderOnStack) resetRetainedReaderVisualState()
        }
        if (name) openPage(name)
        else inboxList.forceActiveFocus()
    }
    component DestinationButton: ToolButton {
        required property string destination
        required property string location
        text: location
        checked: window.activeLocation === location
        checkable: true
        display: AbstractButton.TextBesideIcon
        implicitHeight: Math.max(window.tapTarget, implicitContentHeight + topPadding + bottomPadding)
        Accessible.name: location
        ToolTip.text: location
        ToolTip.visible: hovered || visualFocus
        background: Rectangle {
            radius: 8
            color: parent.checked ? "#dcece7" : parent.hovered ? "#eaf2ef" : "transparent"
            border.width: parent.visualFocus ? 2 : 0
            border.color: window.accent
        }
        onClicked: window.navigateTo(destination)
    }
    component Destinations: ColumnLayout {
        spacing: 4
        DestinationButton { objectName: "navInbox"; destination: ""; location: qsTr("Inbox"); icon.name: "mail-receive"; Layout.fillWidth: true }
        DestinationButton { objectName: "navAccounts"; destination: "GmailAccountsPage"; location: qsTr("Accounts"); icon.name: "user-group"; Layout.fillWidth: true }
        DestinationButton { objectName: "navAgents"; destination: "AgentThreadsPage"; location: qsTr("Agents"); icon.name: "dialog-messages"; Layout.fillWidth: true }
        DestinationButton { objectName: "navSettings"; destination: "SettingsPage"; location: qsTr("Settings"); icon.name: "configure"; Layout.fillWidth: true }
    }
    component DrawerAction: ToolButton {
        id: action
        font: window.themeFont
        leftPadding: 16
        rightPadding: 16
        topPadding: 12
        bottomPadding: 12
        implicitHeight: Math.max(window.tapTarget, implicitContentHeight + topPadding + bottomPadding)
        Layout.fillWidth: true
        Accessible.name: text
        contentItem: RowLayout {
            spacing: 16
            Kirigami.Icon {
                objectName: "navigationIcon"
                source: action.icon.name
                color: action.checked ? window.accent : window.ink
                isMask: true
                Layout.preferredWidth: 24
                Layout.preferredHeight: 24
                Layout.alignment: Qt.AlignTop
            }
            Label {
                objectName: "navigationLabel"
                text: action.text
                font: action.font
                color: action.checked ? window.accent : window.ink
                horizontalAlignment: Text.AlignLeft
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.alignment: Qt.AlignVCenter
            }
        }
        background: Rectangle {
            radius: 8
            color: action.checked ? "#dcece7" : action.down || action.hovered ? "#eaf2ef" : "transparent"
            border.width: action.visualFocus ? 2 : 0
            border.color: window.accent
        }
    }
    readonly property real edgeSpacing: compactInbox ? 8 : Math.max(18, Kirigami.Units.largeSpacing)
    readonly property int actionIconSize: 20
    // R65: Android "remove animations" / tests can switch motion off.
    property bool reduceMotion: typeof platformMotion !== "undefined" && platformMotion.reduced
    // R63: thin margins and gaps on phones.
    readonly property real cardGap: compactDensity ? 4 : 12
    // R67: stable initials avatar per sender; server images can replace it later.
    readonly property var avatarPalette: ["#397d73", "#5b6abf", "#b0592f", "#7a5aa6", "#2f7fa8", "#9a6a12", "#a3465f", "#4f7d2f"]
    function avatarColor(name) {
        let hash = 0
        const text = String(name || "?").toLowerCase()
        for (let i = 0; i < text.length; ++i) hash = (hash * 31 + text.charCodeAt(i)) >>> 0
        return avatarPalette[hash % avatarPalette.length]
    }
    function avatarInitials(name) {
        const text = String(name || "").trim()
        // R67: a bare address-only sender (no display name) shows the address's
        // first letter, not first+last of its local/domain words.
        if (/^[^\s<>"]+@[^\s<>"]+$/.test(text))
            return text[0].toUpperCase()
        const words = text.replace(/\[bot\]|[<>"@].*$/gi, "").replace(/[^\p{L}\p{N}\s]/gu, " ").trim().split(/\s+/).filter(w => w.length)
        if (!words.length) return "?"
        return (words[0][0] + (words.length > 1 ? words[words.length - 1][0] : "")).toUpperCase()
    }
    // R63 item 13: mail preheaders often start with invisible or unrenderable
    // characters (zero-width, combining grapheme joiner, BOM, private use,
    // variation selectors, pictographs the phone font lacks).
    function cleanPreview(text) {
        // R63: drop leading invisible, private-use, variation-selector and emoji
        // characters. Spelled with surrogate pairs: the QML engine has no \p{}.
        return String(text || "").replace(/^(?:[\s\u00ad\u034f\u061c\u115f\u1160\u17b4\u17b5\u180b-\u180f\u200b-\u200f\u202a-\u202e\u2060-\u206f\u2190-\u21ff\u2300-\u23ff\u2460-\u27bf\u2900-\u297f\u2b00-\u2bff\u3164\ufe00-\ufe0f\ufeff\uffa0\ue000-\uf8ff]|\ud83c[\udc00-\udfff]|\ud83d[\udc00-\udfff]|\ud83e[\udc00-\udfff]|\udb40[\udc00-\udc7f]|[\udb80-\udbff][\udc00-\udfff])+/, "")
            // R66: agent report boilerplate labels are not the preview.
            .replace(/^(?:\**\s*(?:What happened|Summary|Result|Итог|Что сделано)\s*:\s*\**\s*)/i, "")
    }
    // R67: real Google contact photos with initials fallback. The fallback
    // keeps the existing circle geometry, palette, and initials; the photo
    // layer fills the same slot only when the device cached server-mediated
    // bytes (card.sender_photo file:// + sender_has_photo flag). Remote mail
    // body images stay blocked; no provider URLs reach the UI.
    component SenderAvatar: Item {
        id: avatarItem
        objectName: "senderAvatar"
        property string name: ""
        property string photoSource: ""
        width: 32
        height: 32
        Rectangle {
            objectName: "senderAvatarInitials"
            anchors.fill: parent
            radius: width / 2
            color: window.avatarColor(parent.name)
            visible: parent.photoSource === ""
            Label {
                anchors.centerIn: parent
                objectName: "senderAvatarGlyph"
                text: window.avatarInitials(avatarItem.name)
                color: "#ffffff"
                font.pointSize: Math.max(7, window.themeFont.pointSize - 2)
                font.weight: Font.DemiBold
            }
        }
        // Installed Kirigami (5.116) provides no Avatar type; a plain Image
        // fills the same 32x32 slot so the photo paints without new imports
        // or row-height change. Initials above keep the circle geometry.
        Image {
            objectName: "senderAvatarImage"
            anchors.fill: parent
            visible: parent.photoSource !== ""
            source: parent.photoSource
            fillMode: Image.PreserveAspectCrop
            cache: true
            asynchronous: false
        }
    }
    component InboxMenuItem: MenuItem {
        id: entry
        font: window.themeFont
        implicitWidth: 280
        width: headerMenu.availableWidth
        implicitHeight: visible ? Math.max(window.tapTarget, contentItem.implicitHeight + topPadding + bottomPadding) : 0
        height: implicitHeight
        leftPadding: 12
        rightPadding: 12
        topPadding: 8
        bottomPadding: 8
        icon.width: window.actionIconSize
        icon.height: window.actionIconSize
        indicator: Item { implicitWidth: 0; implicitHeight: 0 }
        contentItem: RowLayout {
            spacing: 12
            Kirigami.Icon {
                source: entry.icon.name
                visible: source.length > 0
                color: window.ink
                Layout.preferredWidth: window.actionIconSize
                Layout.preferredHeight: window.actionIconSize
            }
            Label {
                objectName: "menuItemLabel"
                text: entry.text
                color: entry.enabled ? window.ink : window.mutedInk
                font: entry.font
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                verticalAlignment: Text.AlignVCenter
            }
            Kirigami.Icon {
                objectName: "densityMenuCheck"
                source: entry.checked ? "dialog-ok" : ""
                visible: entry.checkable
                color: window.accent
                Layout.preferredWidth: entry.checkable ? 20 : 0
                Layout.preferredHeight: 20
            }
        }
        background: Rectangle {
            radius: 4
            color: entry.highlighted || entry.down ? "#e7f1ee" : "transparent"
            border.width: entry.visualFocus ? 1 : 0
            border.color: window.accent
        }
    }
    color: canvas
    Material.theme: Material.Light
    Material.background: canvas
    Material.foreground: ink
    Material.accent: accent
    Material.primary: accent
    palette.window: canvas
    palette.windowText: ink
    palette.base: surface
    palette.alternateBase: canvas
    palette.text: ink
    palette.button: surface
    palette.buttonText: ink
    palette.toolTipBase: surface
    palette.toolTipText: ink
    palette.highlight: accent
    palette.highlightedText: surface
    palette.placeholderText: mutedInk
    Kirigami.Theme.inherit: false
    Kirigami.Theme.textColor: ink
    Kirigami.Theme.disabledTextColor: mutedInk
    Kirigami.Theme.backgroundColor: surface
    Kirigami.Theme.alternateBackgroundColor: canvas
    Kirigami.Theme.highlightColor: accent
    Kirigami.Theme.highlightedTextColor: surface
    Kirigami.Theme.focusColor: accent
    Kirigami.Theme.hoverColor: accent
    required property var api
    required property var updater
    required property var store
    required property var timeRules
    property var cardStore: store
    property var gmailAccounts: []
    // Recomputed only when the connected-account list changes, not per row.
    readonly property var accountLabels: {
        const addresses = gmailAccounts.map(a => String(a.address || "").trim()).filter(a => a.length)
        const parts = addresses.map(a => { const i = a.lastIndexOf("@"); return i > 0 ? [a.slice(0, i), a.slice(i + 1)] : [a, ""] })
        const domainUnique = parts.map(p => p[1] && parts.filter(q => q[1].toLowerCase() === p[1].toLowerCase()).length === 1)
        const labels = parts.map((p, i) => domainUnique[i] ? p[1] : p[0])
        // Prefer a unique domain over another account's identical local part.
        return addresses.reduce((result, address, i) => {
            const collision = !domainUnique[i] && labels.some((label, j) => j !== i && label.toLowerCase() === labels[i].toLowerCase())
            result[address.toLowerCase()] = collision ? address : labels[i]
            return result
        }, {})
    }
    function accountLabel(address) {
        const full = String(address || "").trim()
        return accountLabels[full.toLowerCase()] || full
    }
    readonly property string reconnectAddress: gmailAccounts.filter(account => account.status === "reauth_required").map(account => account.address).join(", ")
    readonly property string reconnectStatus: reconnectAddress ? qsTr("Gmail access for %1 expired. Reconnect it in Accounts → Connect account…").arg(reconnectAddress) : ""
    function reloadGmailAccounts() {
        if (stack.currentItem && stack.currentItem.objectName === "gmailAccountsPage") {
            stack.currentItem.reload()
            return
        }
        if (!api || typeof api.get !== "function") return
        api.get("/v1/gmail/accounts", function(error, response) {
            if (!error && response && Array.isArray(response.body)) gmailAccounts = response.body
        })
    }
    Component.onCompleted: { inboxReady = true; reloadGmailAccounts(); recordCompletedSync() }
    onActiveChanged: if (active) reloadGmailAccounts()
    property var captureActions: ({})
    property var cardHandles: ({})
    property string dragCardId: ""
    property int dragTargetIndex: -1
    property real dragOffset: 0
    property string dragFeedback: ""
    property var expandedBundles: ({})
    property string layingOutBundle: ""
    property var bundleSections: ({})
    property var sectionStarts: ({})
    property var bundleSummaries: ({})
    property var bundleOpeners: ({})
    function bundleTitle(card) {
        return BundlePresentation.title(card, bundleSummaries[card.bundle_id])
    }
    function mailSender(card) {
        const name = String(card.sender_name || "").trim()
        return name || String(card.sender_address || "").trim()
    }
    function senderKey(card) {
        return String(card.sender_address || "").trim().toLowerCase() || ("card:" + String(card.id || ""))
    }
    function mailArrival(card) {
        if (!card.received_at) return ""
        const arrived = new Date(card.received_at)
        if (isNaN(arrived.getTime())) return ""
        const now = new Date()
        if (arrived.getFullYear() === now.getFullYear() && arrived.getMonth() === now.getMonth() && arrived.getDate() === now.getDate())
            return Qt.formatDateTime(arrived, "HH:mm")
        if (arrived.getFullYear() === now.getFullYear())
            return Qt.formatDateTime(arrived, "d MMM HH:mm")
        return Qt.formatDateTime(arrived, "d MMM yyyy HH:mm")
    }
    function cardKindLabel(card) {
        const kind = String(card.source_kind || card.source || "")
        const labels = {
            manual: qsTr("Task"), journal: qsTr("Journal"), todo: qsTr("To-do"),
            reminder: qsTr("Reminder"), meeting: qsTr("Meeting"), research_result: qsTr("Agent"),
            agent: qsTr("Agent"), home_assistant: qsTr("Home Assistant"), dating_app: qsTr("Dating")
        }
        return labels[kind] || (kind ? kind.charAt(0).toUpperCase() + kind.slice(1) : "")
    }
    function toggleBundle(bundleId) {
        const opener = bundleOpeners[bundleId]
        const headerY = opener ? opener.mapToItem(inboxList, 0, 0).y : 0
        // First lay out cheap slots at their estimated member heights; their
        // collapsed y positions all coincide and must not incubate every row.
        layingOutBundle = bundleId
        const next = Object.assign({}, searching ? searchCollapsedBundles : expandedBundles)
        next[bundleId] = !next[bundleId]
        if (searching) searchCollapsedBundles = next
        else expandedBundles = next
        inboxList.forceLayout()
        layingOutBundle = ""
        // Layouts polish after callLater; anchor against their rendered geometry.
        window.frameSwapped.connect(function restoreHeader() {
            window.frameSwapped.disconnect(restoreHeader)
            const currentOpener = bundleOpeners[bundleId]
            if (currentOpener) {
                inboxList.contentY += currentOpener.mapToItem(inboxList, 0, 0).y - headerY
                currentOpener.forceActiveFocus()
            }
        })
    }
    function emailCountText(count) {
        const value = Number(count)
        // %n plural: Qt selects one/few/many for ru/be, singular/plural for en.
        return qsTr("%n email", "", value)
    }
    function archiveBundle(bundleId) {
        const selectedBefore = selectedCardId
        let next = null
        if (readerOpen && selectedBefore && bundleModel) {
            const rows = bundleModel.rows
            for (let i = 0; i < rows.length; ++i) {
                const entry = rows[i]
                if (entry && entry.cardId === selectedBefore && entry.card
                        && entry.card.bundle_id === bundleId) {
                    next = captureArchiveContinuation(selectedBefore)
                    break
                }
            }
        }
        const result = store.archiveBundleNow(bundleId)
        if (!result || !result.token || Number(result.count) < 1) return false
        bundleArchiveToken = result.token
        mailArchiveUndoOp = ""
        archiveUndoAvailable = true
        bundleArchiveStatus = Number(result.count) === 1 ? qsTr("Archived") : qsTr("Archived %1").arg(emailCountText(result.count))
        // ponytail: pinned members survive archiveBundleNow; advance only when
        // the open card was actually removed, no pinned predicate duplicated.
        if (next && store.cardIds().indexOf(selectedBefore) < 0) next()
        return true
    }
    function showArchiveUndo(opId, action) {
        mailArchiveUndoOp = action === "spam" ? opId : ""
        archiveUndoAvailable = true
        bundleArchiveToken = action === "archive" ? opId : ""
        bundleArchiveStatus = action === "spam" ? qsTr("Marked as spam") : qsTr("Archived")
    }
    function showOperationFailure(opId, status, response) {
        if (opId === mailArchiveUndoOp) {
            mailArchiveUndoOp = ""
            archiveUndoAvailable = false
        }
        // Retained writes have one persistent, actionable status line, not a toast.
        if (store.saveFailed && store.retainedWriteFailed(opId)) return
        // Reconnect state belongs exclusively to the current account list.
        if (response && response.code === "gmail_reconnect_required") {
            if (!archiveUndoAvailable) bundleArchiveStatus = ""
            reloadGmailAccounts()
        } else {
            operationError = qsTr("Action failed (HTTP %1).").arg(status)
            operationErrorTimer.restart()
        }
    }
    function undoBundleArchive() {
        if (mailArchiveUndoOp.length > 0) {
            const op = mailArchiveUndoOp
            mailArchiveUndoOp = ""
            store.undoQueuedOp(op)
            archiveUndoAvailable = false
            bundleArchiveStatus = ""
            return true
        }
        const restored = bundleArchiveToken.length > 0 && store.undoBundleArchive(bundleArchiveToken)
        bundleArchiveToken = ""
        archiveUndoAvailable = false
        if (restored) {
            bundleArchiveStatus = ""
        } else {
            bundleArchiveStatus = qsTr("Undo has expired.")
            undoExpiredNoticeTimer.restart()
        }
        return restored
    }
    property string updateStatus: ""
    property string updateVersion: ""
    property string bundleArchiveToken: ""
    property string mailArchiveUndoOp: ""
    property string bundleArchiveStatus: ""
    property bool archiveUndoAvailable: false
    // Error expiry changes presentation only; outbox and Undo remain store-owned.
    property string operationError: ""
    // Only a failed foreground return owns a persistent draft warning.
    // Background cache errors have bounded presentation, not draft ownership.
    readonly property string localStorageError: noteDialog.saveError || createDialog.saveError
    Timer {
        id: operationErrorTimer
        objectName: "operationErrorTimer"
        interval: 8000
        repeat: false
        onTriggered: window.operationError = ""
    }
    Connections {
        target: store
        ignoreUnknownSignals: true
        function onBundleArchiveExpired(token) {
            if (token !== window.bundleArchiveToken) return
            window.bundleArchiveToken = ""
            window.archiveUndoAvailable = false
            window.bundleArchiveStatus = ""
        }
        function onOperationFailed(opId, status, response) { window.showOperationFailure(opId, status, response) }
        function onStorageError(message) {
            window.operationError = qsTr("Couldn't save on this device.")
            operationErrorTimer.restart()
        }
        function onRequestCards(path) { window.reloadGmailAccounts() }
        function onFlushFinished() { window.reloadGmailAccounts() }
    }
    Timer {
        id: undoExpiredNoticeTimer
        interval: 2200
        repeat: false
        onTriggered: if (window.bundleArchiveStatus === qsTr("Undo has expired.")) window.bundleArchiveStatus = ""
    }
    Timer {
        id: updateResultTimer
        objectName: "updateResultTimer"
        interval: 4000
        repeat: false
        onTriggered: window.updateStatus = ""
    }


    // Drop the dragged card at the row the reorder handle was released over.
    function commitCardDrag(cardId, targetIndex) {
        const entry = bundleModel.sourceEntries.find(entry => entry.cardId === cardId)
        if (!entry || entry.card.source === "mail") return false
        const sourceIndex = store.cardIds().indexOf(cardIdAt(targetIndex))
        return sourceIndex >= 0 && store.moveCardTo(cardId, sourceIndex)
    }
    function cardIdAt(row) {
        return row >= 0 && row < bundleModel.rows.length ? bundleModel.rows[row].cardId : ""
    }
    // One reader-open path for the inbox row and for local-Archive continuation:
    // openPage owns the reader identity, selection highlight and close callback.
    function openReaderEntry(entry) {
        const card = entry.card
        if (card.source === "mail" && card.unread) store.enqueueOp(entry.cardId, "gmail.mark_read")
        openPage("MailDetailPage", {
            store: window.cardStore, cardId: entry.cardId, cardTitle: entry.title,
            accountName: card.account_name || "", card: card,
            requestNote: function(detailCardId, note) {
                noteDialog.cardId = detailCardId
                noteField.text = note
                noteDialog.open()
            },
            requestArchiveUndo: function(opId, action) { window.showArchiveUndo(opId, action) }
        })
    }
    // Local Archive continuation: choose the next presented, reader-openable
    // card from the pre-removal presentation snapshot and return an opener for
    // it, or null when none exists. Scanning starts strictly after the archived
    // card, so the action's own removed scope is excluded; hidden collapsed
    // bundle members and rows with no reader document are not destinations.
    // The presented order decides what comes next, never CardStore.cardIds, and
    // continuation never goes backwards or wraps to the top of the list.
    function captureArchiveContinuation(cardId) {
        if (!readerOpen || !cardId || selectedCardId !== cardId || !bundleModel) return null
        const rows = bundleModel.rows
        let at = -1
        for (let i = 0; i < rows.length; ++i)
            if (rows[i] && rows[i].cardId === cardId) { at = i; break }
        if (at < 0) return null
        const candidates = []
        for (let i = at + 1; i < rows.length; ++i) {
            const entry = rows[i]
            const card = entry ? entry.card : null
            if (!entry || !entry.cardId || !card) continue
            if (card.bundle_leader === false && (window.searching
                    ? window.searchCollapsedBundles[card.bundle_id] : !window.expandedBundles[card.bundle_id])) continue
            candidates.push(entry)
        }
        if (!candidates.length) return null
        return function() {
            const survivingIds = store.cardIds()
            for (let i = 0; i < candidates.length; ++i) {
                const entry = candidates[i]
                if (survivingIds.indexOf(entry.cardId) >= 0) {
                    openReaderEntry(entry)
                    return
                }
            }
        }
    }

    // The card-controls capture opens the real dialog, records a frame while it is
    // rendered open, and only then accepts it, so the visible dialog itself is
    // evidence rather than just its after-effect.
    function captureOpenCreateDialog(title, summary) {
        createTitle.text = title
        createSummary.text = summary
        createDialog.open()
        return createDialog.visible
    }
    function captureAcceptCreateDialog() {
        const oldCount = store.cardIds().length
        createDialog.accept()
        createDialog.visible = false
        return store.cardIds().length === oldCount + 1
    }
    function captureCloseCreateDialog() { createDialog.close() }
    function captureNoteDialogCardId() { return noteDialog.visible ? noteDialog.cardId : "" }
    function captureCloseNoteDialog() {
        noteDialog.reject()
        noteDialog.visible = false
    }
    function captureCardIds() { return store.cardIds() }
    function captureOpenActions(cardId) {
        const action = captureActions[cardId]
        if (!action) return false
        action.clicked()
        return true
    }
    function captureSnooze(cardId, localDateTimeValue) {
        const action = captureActions[cardId]
        if (!action) return "missing-card-action"
        return action.captureSnooze(localDateTimeValue) ? "accepted" : "rejected"
    }
    function capturePinMoveUp(cardId) {
        const action = captureActions[cardId]
        if (!action) return "missing-card-action"
        if (!action.pinned) return "not-pinned"
        action.movePin(-1)
        return store.pinnedCardIds()[0] === cardId ? "moved" : "unchanged"
    }
    onClosing: function(close) {
        close.accepted = !(Qt.platform.os === "android" && handleBack())
    }
    // Real popup state: only these named dialogs/menu count. The Overlay item
    // itself exists and stays visible with no popup open, so its visible flag
    // must never proxy for "a popup is open" (it hid the Android native body).
    readonly property bool actualPopupsVisible: !!((navigationDrawer && navigationDrawer.visible) || (headerMenu && headerMenu.visible)
        || (noteDialog && noteDialog.visible) || (createDialog && createDialog.visible)
        || (deleteJournalDialog && deleteJournalDialog.visible))
    function handleBack() {
        if (navigationDrawer.visible) { navigationDrawer.close(); return true }
        if (headerMenu.visible) { headerMenu.close(); return true }
        if (noteDialog.visible) { noteDialog.reject(); return true }
        if (createDialog.visible) { createDialog.reject(); return true }
        if (deleteJournalDialog.visible) { deleteJournalDialog.reject(); return true }
        // The overlay item also exists without a popup; it must not swallow Back.
        if (stack.depth > 1) {
            if (stack.currentItem === mailDetailPage) closeReader()
            else stack.pop()
            return true
        }
        if (readerOpen) {
            closeReader()
            return true
        }
        if (searching || (searchShown && !desktopNavigation)) {
            searchQuery = ""
            inboxSearch.clear()
            searchShown = false
            inboxList.forceActiveFocus()
            return true
        }
        return false
    }
    function resetRetainedReaderVisualState() {
        if (!mailDetailPage) return
        mailDetailPage.opacity = 1
        mailDetailPage.scale = 1
        mailDetailPage.x = 0
        mailDetailPage.y = 0
    }
    function closeReader() {
        if (!readerOpen && (!mailDetailPage || !mailDetailPage.visible)) return
        saveInboxScroll(selectedCardId)
        readerOpen = false
        // Archive immediately reuses this retained item for its successor;
        // an unfinished pop animation would move the re-pushed page halfway out.
        if (stack.currentItem === mailDetailPage && stack.depth > 1) {
            stack.pop(StackView.Immediate)
            resetRetainedReaderVisualState()
        } else if (mailDetailPage) {
            mailDetailPage.visible = false
        }
        inboxList.forceActiveFocus()
    }
    // Move the same reader, not a second document, across the breakpoint.
    // StackView never owns this explicitly created item, so pop cannot destroy it.
    function placeReader() {
        if (!mailDetailPage || !readerOpen || relocatingReader) return
        relocatingReader = true
        if (desktopReader) {
            if (stack.currentItem === mailDetailPage) stack.pop(StackView.Immediate)
            mailDetailPage.parent = readerHost
            mailDetailPage.embeddedMode = true
            resetRetainedReaderVisualState()
            mailDetailPage.anchors.fill = readerHost
            mailDetailPage.visible = true
        } else if (stack.currentItem !== mailDetailPage) {
            saveInboxScroll(selectedCardId)
            mailDetailPage.anchors.fill = null
            mailDetailPage.parent = stack
            mailDetailPage.embeddedMode = false
            resetRetainedReaderVisualState()
            stack.push(mailDetailPage, StackView.Immediate)
        } else {
            mailDetailPage.opacity = 1
            mailDetailPage.scale = 1
            mailDetailPage.visible = true
        }
        relocatingReader = false
    }
    property real inboxScrollPosition: 0
    // Raw contentY drifts a few px when Back re-runs layout (rows re-estimated
    // after delegates were culled). Anchor on the opened card's measured
    // viewport y instead and correct contentY to restore that measurement.
    property var inboxScrollAnchorId: ""
    property real inboxScrollAnchorY: 0
    function saveInboxScroll(cardId) {
        inboxScrollPosition = inboxList.contentY - inboxList.originY
        inboxScrollAnchorId = ""
        for (let row = 0; row < inboxList.count; ++row) {
            if (cardIdAt(row) !== cardId) continue
            const item = inboxList.itemAtIndex(row)
            if (!item) break
            inboxScrollAnchorId = cardId
            inboxScrollAnchorY = item.mapToItem(inboxList, 0, 0).y
            break
        }
        // Desktop readers do not lock the list to the selected card. When it
        // has scrolled away, remember the current visible anchor for phone Back.
        if (!inboxScrollAnchorId) {
            const anchor = bundleModel.captureAnchor()
            if (anchor) {
                inboxScrollAnchorId = anchor.ids[0]
                inboxScrollAnchorY = anchor.offset
            }
        }
    }
    function restoreInboxScroll() {
        inboxList.forceLayout()
        inboxList.contentY = inboxList.originY + inboxScrollPosition
        if (!inboxScrollAnchorId) return
        for (let row = 0; row < inboxList.count; ++row) {
            if (cardIdAt(row) !== inboxScrollAnchorId) continue
            const item = inboxList.itemAtIndex(row)
            if (!item) break
            for (let pass = 0; pass < 3; ++pass) {
                const delta = item.mapToItem(inboxList, 0, 0).y - inboxScrollAnchorY
                if (delta === 0) break
                inboxList.contentY += delta
            }
            break
        }
    }
    property var mailDetailPage: null
    function openPage(name, properties) {
        if (stack.depth === 1) saveInboxScroll((properties || {}).cardId || "")
        const page = pagesDir.toString() + name + ".qml"
        if (name === "MailDetailPage") {
            const values = Object.assign({store: window.cardStore, cardTitle: "", accountName: "", openLinks: true}, properties || {}, {
                embeddedMode: desktopReader,
                requestClose: function() { window.closeReader() },
                requestArchiveContinuation: function(cardId) { return window.captureArchiveContinuation(cardId) },
                // The retained reader follows the window's real popup state so
                // its Android WebView hides only while a real dialog/menu is open.
                ownerPopupVisible: Qt.binding(function() { return window.actualPopupsVisible }),
                // The Android WebView is above Qt, so leave the actual Undo
                // target uncovered without reflowing the inbox underneath it.
                bottomPadding: Qt.binding(function() {
                    return Qt.platform.os === "android" && bundleArchiveUndoBar.visible
                        ? bundleArchiveUndoBar.height + bundleArchiveUndoBar.anchors.bottomMargin : 0
                })
            })
            selectedCardId = values.cardId || ""
            if (!mailDetailPage) {
                // An existing item is not owned/destroyed by StackView on pop.
                const component = Qt.createComponent(page)
                mailDetailPage = component.createObject(stack, values)
            } else {
                for (const key of Object.keys(values)) mailDetailPage[key] = values[key]
                mailDetailPage.reload()
            }
            if (!mailDetailPage) return
            readerOpen = true
            placeReader()
        } else {
            if (readerOpen) closeReader()
            const values = Object.assign({api: api}, properties || {})
            if (name === "AgentThreadsPage") values.store = window.cardStore
            if (name === "GmailAccountsPage") values.accountsLoaded = function(accounts) { window.gmailAccounts = accounts }
            if (name === "SettingsPage") values.updater = window.updater
            stack.push(page, values)
        }
    }
    function clock(card) { return card.timed ? timeRules.display(card.at || "") : "" }

    // R55/R9: connectivity is not proof of durable offline body availability.
    property double lastSyncAt: 0
    property bool offlineDetailsShown: false
    readonly property bool contentSyncIncomplete: store.mailSyncComplete === false
    readonly property bool syncStatusVisible: !store.online || store.pendingOps > 0
        || store.saveFailed === true || localStorageError.length > 0
    function recordCompletedSync() {
        if (store.online && store.mailSyncComplete === true && store.pendingOps === 0 && !store.saveFailed && !localStorageError)
            lastSyncAt = Date.now()
    }
    Connections {
        target: store
        ignoreUnknownSignals: true
        function onMailSyncStateChanged() { window.recordCompletedSync() }
        function onPendingOpsChanged() { window.recordCompletedSync() }
        function onOnlineChanged() { if (store.online) window.offlineDetailsShown = false }
    }
    function offlineSummary() {
        const parts = []
        if (localStorageError) parts.push(localStorageError)
        if (!store.online) parts.push(qsTr("Can't reach the server"))
        else if (store.saveFailed) parts.push(qsTr("Couldn't save to server"))
        if (store.pendingOps > 0) parts.push(qsTr("%n change waiting", "", store.pendingOps))
        return parts.join(" · ")
    }

    // R63: one slim app bar; the reader (R59) brings its own bar instead.
    header: ToolBar {
        visible: !(stack.depth > 1 && stack.currentItem === window.mailDetailPage)
        padding: 0
        leftPadding: window.edgeSpacing
        rightPadding: window.edgeSpacing
        background: Rectangle {
            color: window.surface
            Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: "#e0e9e6" }
        }
        ColumnLayout {
            width: parent.width
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 0
            RowLayout {
                spacing: 0
                Layout.fillWidth: true
                Layout.preferredHeight: 52
                ToolButton {
                    objectName: "openNavigation"
                    visible: !window.desktopNavigation
                    text: qsTr("Navigation")
                    icon.name: "application-menu"
                    display: AbstractButton.IconOnly
                    implicitWidth: window.tapTarget
                    implicitHeight: window.tapTarget
                    Accessible.name: text
                    ToolTip.text: text
                    ToolTip.visible: hovered || visualFocus
                    onClicked: navigationDrawer.open()
                }
                // Kirigami.Heading does not inherit the window font; level 3 = 1.15x of the scaled themeFont.
                Kirigami.Heading { text: window.activeLocation; color: window.ink; level: 3; font.family: window.themeFont.family; font.pointSize: window.themeFont.pointSize * 1.15; Layout.fillWidth: true; elide: Text.ElideRight }
                ToolButton {
                    objectName: "toggleSearch"
                    visible: !window.desktopNavigation && stack.depth === 1
                    text: qsTr("Search inbox")
                    icon.name: "edit-find"
                    display: AbstractButton.IconOnly
                    implicitWidth: window.tapTarget
                    implicitHeight: window.tapTarget
                    Accessible.name: text
                    ToolTip.text: text
                    ToolTip.visible: hovered || visualFocus
                    onClicked: { window.searchShown = !window.searchShown; if (window.searchShown) inboxSearch.forceActiveFocus() }
                }
                ToolButton {
                    id: addCardButton
                    objectName: "addCardButton"
                    text: qsTr("Add card")
                    icon.name: "list-add"
                    icon.width: 24
                    icon.height: 24
                    icon.color: window.accent
                    display: window.compactInbox ? AbstractButton.IconOnly : AbstractButton.TextBesideIcon
                    implicitHeight: window.tapTarget
                    implicitWidth: window.compactInbox ? window.tapTarget : implicitContentWidth + leftPadding + rightPadding
                    Material.foreground: window.accent
                    palette.buttonText: window.accent
                    Accessible.name: text
                    ToolTip.text: text
                    ToolTip.visible: hovered
                    background: Rectangle {
                        radius: 24
                        color: addCardButton.down ? "#e7f1ee" : addCardButton.hovered ? "#f3f7f6" : "transparent"
                        border.width: addCardButton.visualFocus ? 2 : 0
                        border.color: window.ink
                    }
                    onClicked: createDialog.open()
                    TapHandler { onTapped: createDialog.open() }
                }
                ToolButton {
                    id: inboxCommandsButton
                    objectName: "inboxCommands"
                    icon.name: "overflow-menu"
                    icon.width: 24
                    icon.height: 24
                    text: qsTr("Inbox commands")
                    display: AbstractButton.IconOnly
                    implicitWidth: window.tapTarget
                    implicitHeight: window.tapTarget
                    Accessible.name: qsTr("Inbox commands")
                    ToolTip.text: Accessible.name
                    onClicked: headerMenu.open()
                    Menu {
                        id: headerMenu
                        objectName: "headerMenu"
                        // Overlay coordinates follow the usable Qt viewport, not screen pixels.
                        parent: Overlay.overlay
                        property point anchorPoint: Qt.point(0, 0)
                        // mapToItem() does not track ancestor layout changes.
                        // Resolve the laid-out trigger each time the popup opens.
                        onAboutToShow: anchorPoint = inboxCommandsButton.mapToItem(parent, inboxCommandsButton.width, inboxCommandsButton.height + 8)
                        width: Math.min(360, Math.max(0, parent.width - 16))
                        height: Math.min(implicitHeight, Math.max(0, parent.height - 16))
                        x: Math.max(8, Math.min(anchorPoint.x - width, parent.width - width - 8))
                        y: Math.max(8, Math.min(anchorPoint.y, parent.height - height - 8))
                        margins: 8
                        padding: 6
                        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
                        // Do not leave the popup overlay intercepting input on a
                        // destination page after its menu item opens that page.
                        exit: Transition {}
                        contentItem: ListView {
                            objectName: "headerMenuActions"
                            implicitHeight: contentHeight
                            model: headerMenu.contentModel
                            currentIndex: headerMenu.currentIndex
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            ScrollIndicator.vertical: ScrollIndicator {}
                        }
                        Material.theme: Material.Light
                        palette.window: window.surface
                        palette.text: window.ink
                        palette.buttonText: window.ink
                        background: Rectangle {
                            implicitWidth: 220
                            color: window.surface
                            radius: Kirigami.Units.cornerRadius
                            border.color: "#dce5e3"
                        }
                        InboxMenuItem { objectName: "headerMenuAccounts"; text: qsTr("Accounts"); icon.name: "user-group"; onTriggered: openPage("GmailAccountsPage") }
                        InboxMenuItem { objectName: "headerMenuAgents"; text: qsTr("Agents"); icon.name: "dialog-messages"; onTriggered: openPage("AgentThreadsPage") }
                        InboxMenuItem { objectName: "headerMenuSettings"; text: qsTr("Settings"); icon.name: "configure"; onTriggered: openPage("SettingsPage") }
                        InboxMenuItem { objectName: "headerMenuEnroll"; text: qsTr("Enroll device"); icon.name: "user-identity"; visible: !api.token; onTriggered: openPage("EnrollmentPage") }
                        InboxMenuItem { objectName: "headerMenuRefresh"; text: qsTr("Sync mail"); icon.name: "view-refresh"; onTriggered: store.retrySync() }
                        InboxMenuItem { objectName: "headerMenuUpdates"; text: qsTr("Check for app updates"); icon.name: "system-software-update"; visible: updater.supported; enabled: !updater.busy; onTriggered: updater.checkForUpdates() }
                        InboxMenuItem { objectName: "densityComfortable"; text: qsTr("Comfortable density"); checkable: true; checked: !window.compactDensity; onTriggered: window.compactDensity = false }
                        InboxMenuItem { objectName: "densityCompact"; text: qsTr("Compact density"); checkable: true; checked: window.compactDensity; onTriggered: window.compactDensity = true }
                    }
                }
            }
            RowLayout {
                objectName: "inboxSearchRow"
                visible: stack.depth === 1 && (window.desktopNavigation || window.searchShown || window.searching)
                Layout.fillWidth: true
                spacing: 8
                Label { text: qsTr("Search inbox"); visible: window.desktopNavigation; color: window.mutedInk }
                TextField {
                    id: inboxSearch
                    objectName: "inboxSearch"
                    Layout.minimumHeight: window.tapTarget
                    Layout.fillWidth: true
                    implicitHeight: Math.max(window.tapTarget, contentHeight + topPadding + bottomPadding)
                    placeholderText: qsTr("Search inbox")
                    Accessible.name: qsTr("Search inbox")
                    text: window.searchQuery
                    onTextEdited: window.searchQuery = text
                    selectByMouse: true
                }
                ToolButton {
                    objectName: "clearInboxSearch"
                    text: qsTr("Clear search")
                    icon.name: "edit-clear"
                    display: AbstractButton.IconOnly
                    implicitWidth: window.tapTarget
                    implicitHeight: window.tapTarget
                    Layout.minimumHeight: window.tapTarget
                    enabled: window.searching
                    Accessible.name: text
                    ToolTip.text: text
                    ToolTip.visible: hovered || visualFocus
                    onClicked: { window.searchQuery = ""; inboxSearch.clear(); inboxList.forceActiveFocus() }
                }
                ComboBox {
                    objectName: "inboxDensity"
                    visible: window.desktopNavigation
                    model: [qsTr("Comfortable"), qsTr("Compact")]
                    currentIndex: window.compactDensity ? 1 : 0
                    Layout.minimumHeight: window.tapTarget
                    implicitHeight: window.tapTarget
                    Accessible.name: qsTr("Inbox density")
                    onActivated: window.compactDensity = currentIndex === 1
                }
            }
            RowLayout {
                objectName: "connectionStatusRow"
                visible: window.syncStatusVisible
                Layout.fillWidth: true
                spacing: 4
                Label {
                    objectName: "connectionStatus"
                    text: window.offlineSummary()
                    color: window.mutedInk
                    font.family: window.themeFont.family
                    font.pointSize: window.phoneTypography ? window.phoneBodyPointSize : window.themeFont.pointSize - window.fontScaleFactor
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                    TapHandler { onTapped: window.offlineDetailsShown = !window.offlineDetailsShown }
                }
                ToolButton {
                    objectName: "offlineRetry"
                    text: qsTr("Retry")
                    implicitHeight: window.tapTarget
                    Layout.minimumHeight: window.tapTarget
                    Layout.minimumWidth: window.tapTarget
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Retry sync")
                    Material.foreground: window.accent
                    palette.buttonText: window.accent
                    onClicked: store.retrySync()
                }
            }
            Label {
                objectName: "offlineDetails"
                visible: window.offlineDetailsShown && (window.localStorageError.length > 0 || (!store.online && store.offlineReason.length > 0))
                text: qsTr("Details: %1").arg(window.localStorageError || store.offlineReason)
                color: window.mutedInk
                font.pointSize: window.themeFont.pointSize - 2 * window.fontScaleFactor
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.bottomMargin: 4
            }
            Label { objectName: "updateStatus"; text: window.updateStatus; visible: text.length > 0; color: window.mutedInk; elide: Text.ElideRight; Layout.fillWidth: true }
            RowLayout {
                objectName: "updateReadyBar"
                visible: window.updateVersion.length > 0
                Layout.fillWidth: true
                spacing: 8
                Label {
                    text: qsTr("Update ready")
                    color: window.ink
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Button {
                    objectName: "updateInstall"
                    text: qsTr("Install")
                    Layout.minimumHeight: window.tapTarget
                    onClicked: updater.installDownloadedUpdate()
                }
            }
            // Reconnect stays a persistent actionable banner (R51, R52), never
            // part of the dismissible Undo bar (R57).
            Rectangle {
                objectName: "reconnectBanner"
                visible: window.reconnectStatus.length > 0
                Layout.fillWidth: true
                Layout.bottomMargin: 6
                implicitHeight: Math.max(window.tapTarget, reconnectRow.implicitHeight) + 8
                radius: Kirigami.Units.cornerRadius
                color: "#fff4df"
                border.color: "#e2c993"
                RowLayout {
                    id: reconnectRow
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 6
                    spacing: 8
                    Label {
                        objectName: "reconnectBannerMessage"
                        text: window.reconnectStatus
                        color: window.ink
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                    Button {
                        objectName: "reconnectBannerButton"
                        text: qsTr("Reconnect")
                        implicitHeight: window.tapTarget
                        contentItem: Label { text: parent.text; color: window.ink; verticalAlignment: Text.AlignVCenter; horizontalAlignment: Text.AlignHCenter }
                        background: Rectangle { radius: 4; color: "#ffffff"; border.color: "#e2c993" }
                        onClicked: window.openPage("GmailAccountsPage")
                    }
                }
            }
            Label { text: window.dragFeedback; visible: text.length > 0; wrapMode: Text.Wrap; Layout.fillWidth: true; Accessible.role: Accessible.AlertMessage }
        }
    }
    // R57: one-line Undo snackbar over the bottom of the list; it never
    // reflows the inbox. The store owns how long Undo stays valid.
    Rectangle {
        id: bundleArchiveUndoBar
        objectName: "bundleArchiveUndoBar"
        parent: window.contentItem
        z: 50
        visible: (window.archiveUndoAvailable || window.bundleArchiveStatus.length > 0 || window.operationError.length > 0)
            && (stack.depth === 1 || (window.readerOpen && stack.currentItem === window.mailDetailPage))
        opacity: visible ? 1 : 0
        Behavior on opacity { enabled: !window.reduceMotion; NumberAnimation { duration: 180 } }
        width: Math.min(parent.width - 2 * 12, 560)
        height: Math.max(window.tapTarget, undoBarRow.implicitHeight + 8)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 16
        radius: 8
        color: "#263b3a"
        RowLayout {
            id: undoBarRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: 16
            anchors.rightMargin: 4
            spacing: 8
            Label {
                objectName: "bundleArchiveUndoMessage"
                text: window.operationError || window.bundleArchiveStatus
                color: "#ffffff"
                font: window.themeFont
                elide: Text.ElideRight
                maximumLineCount: 1
                Layout.fillWidth: true
            }
            Button {
                id: bundleArchiveUndoButton
                objectName: "bundleArchiveUndoButton"
                visible: window.archiveUndoAvailable
                text: qsTr("Undo")
                implicitWidth: Math.max(64, implicitContentWidth + leftPadding + rightPadding)
                implicitHeight: window.tapTarget
                flat: true
                contentItem: Label { text: bundleArchiveUndoButton.text; color: "#9fe0d3"; font.weight: Font.DemiBold; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter }
                background: Rectangle {
                    radius: 4
                    color: bundleArchiveUndoButton.down ? "#3a5553" : "transparent"
                    border.width: bundleArchiveUndoButton.visualFocus ? 2 : 0
                    border.color: "#9fe0d3"
                }
                onClicked: window.undoBundleArchive()
            }
        }
    }
    Connections {
        target: updater
        ignoreUnknownSignals: true
        // R64: automatic checks are silent; only a manual check shows progress.
        function onBusyChanged() {
            updateResultTimer.stop()
            if (updater.busy && !updater.automatic) {
                window.updateStatus = updater.downloadPercent >= 0
                    ? qsTr("Downloading update (%1%)…").arg(updater.downloadPercent)
                    : qsTr("Checking for updates…")
            } else {
                window.updateStatus = ""
            }
        }
        function onProgressChanged() {
            if (updater.busy && !updater.automatic && updater.downloadPercent >= 0)
                window.updateStatus = qsTr("Downloading update (%1%)…").arg(updater.downloadPercent)
        }
        function onNoUpdateAvailable() {
            window.updateStatus = qsTr("No update available")
            updateResultTimer.restart()
        }
        // R64: a verified predownload shows one non-blocking Install line;
        // tapping it opens Android's installer directly.
        function onUpdateReady(version, sha256) {
            updateResultTimer.stop()
            window.updateVersion = version
            window.updateStatus = ""
        }
        function onInstallConsentRequired() {
            updateResultTimer.stop()
            window.updateStatus = qsTr("Allow installs from Litterbox in Android settings, then tap Install again")
        }
        function onErrorOccurred(message) {
            updateResultTimer.stop()
            window.updateStatus = message
        }
    }
    Drawer {
        id: navigationDrawer
        objectName: "navigationDrawer"
        width: Math.min(window.width - 48, Math.max(260, Kirigami.Units.gridUnit * 16))
        height: window.height
        edge: Qt.LeftEdge
        // Device floor: x=80 opens and x=40 does not at either 64 or 96 margin,
        // so 80 px is a platform floor the margin does not tune. gridUnit is 18
        // here (18 * 4 = 72, 18 * 5 = 90), so no integer multiple lands on the
        // measured floor: pin 80 px directly instead of a gridUnit multiple.
        dragMargin: window.desktopNavigation ? Application.styleHints.startDragDistance : 80
        onClosed: {
            if (!window.focusSearchAfterDrawerClose) return
            window.focusSearchAfterDrawerClose = false
            Qt.callLater(function() { inboxSearch.forceActiveFocus() })
        }
        background: Rectangle { color: window.surface }
        contentItem: ScrollView {
            contentWidth: availableWidth
            clip: true
            ColumnLayout {
                width: navigationDrawer.availableWidth
                spacing: 4
                Label { text: qsTr("Litterbox"); font: Qt.font({family: window.themeFont.family, pointSize: window.themeFont.pointSize, bold: true}); color: window.ink; padding: 24; Layout.fillWidth: true }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.margins: 8
                    spacing: 4
                    DrawerAction { objectName: "navInbox"; text: qsTr("Inbox"); icon.name: "mail-receive"; checkable: true; autoExclusive: true; checked: window.activeLocation === text; onClicked: window.navigateTo("") }
                    DrawerAction { objectName: "navAccounts"; text: qsTr("Accounts"); icon.name: "user-group"; checkable: true; autoExclusive: true; checked: window.activeLocation === text; onClicked: window.navigateTo("GmailAccountsPage") }
                    DrawerAction {
                        objectName: "navAgents"
                        text: qsTr("Agents")
                        icon.name: "dialog-messages"
                        checkable: true
                        autoExclusive: true
                        checked: window.activeLocation === text
                        onClicked: window.navigateTo("AgentThreadsPage")
                    }
                    DrawerAction {
                        objectName: "navSettings"
                        text: qsTr("Settings")
                        icon.name: "configure"
                        checkable: true
                        autoExclusive: true
                        checked: window.activeLocation === text
                        onClicked: window.navigateTo("SettingsPage")
                    }
                    DrawerAction {
                        objectName: "navigationSearch"
                        text: qsTr("Search inbox")
                        icon.name: "edit-find"
                        Layout.topMargin: 8
                        onClicked: {
                            window.searchShown = true
                            window.focusSearchAfterDrawerClose = true
                            window.navigateTo("")
                        }
                    }
                }
            }
        }
    }
    Rectangle {
        id: desktopNav
        objectName: "desktopNavigation"
        visible: window.desktopNavigation
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Math.max(180, Kirigami.Units.gridUnit * 10)
        color: "#edf4f1"
        ScrollView {
            anchors.fill: parent
            anchors.margins: 12
            clip: true
            Destinations { width: desktopNav.width - 24 }
        }
    }
    Shortcut {
        sequence: "Alt+Left"
        enabled: !window.actualPopupsVisible
        onActivated: window.handleBack()
    }
    SplitView {
        id: inboxSplit
        objectName: "inboxSplit"
        anchors.left: desktopNav.visible ? desktopNav.right : parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        orientation: Qt.Horizontal
        handle: Rectangle {
            implicitWidth: 12
            activeFocusOnTab: true
            Accessible.role: Accessible.Slider
            Accessible.name: qsTr("Inbox pane width")
            Keys.onLeftPressed: stack.SplitView.preferredWidth = Math.max(400, stack.width - 32)
            Keys.onRightPressed: stack.SplitView.preferredWidth = Math.min(inboxSplit.width - 532, stack.width + 32)
            color: SplitHandle.pressed ? "#cbded8" : SplitHandle.hovered ? "#e0e9e6" : window.canvas
            Rectangle {
                anchors.centerIn: parent
                width: 2
                height: 40
                radius: 1
                color: window.mutedInk
            }
        }
    StackView {
        id: stack
        objectName: "pageStack"
        focus: true
        SplitView.minimumWidth: window.desktopReader ? 400 : 0
        SplitView.preferredWidth: window.width * 0.43
        SplitView.fillWidth: !readerHost.visible
        // Sliding the inbox moves its ListView viewport out of the window,
        // causing whole rows of Controls to be destroyed and recreated.
        pushExit: null
        popEnter: null
        Keys.onBackPressed: function(event) {
            if (window.handleBack()) event.accepted = true
        }
        // Esc and Alt+Left leave any pushed page; open menus and dialogs
        // keep their own Escape handling before keys bubble up to here.
        Keys.onEscapePressed: function(event) {
            if (window.handleBack()) event.accepted = true
        }
        Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Left && (event.modifiers & Qt.AltModifier) && window.handleBack())
                event.accepted = true
        }
        onCurrentItemChanged: {
            if (!window.relocatingReader && depth === 1 && window.mailDetailPage && window.mailDetailPage.parent === stack)
                window.readerOpen = false
            if (depth > 1 && currentItem && currentItem !== window.mailDetailPage)
                currentItem.forceActiveFocus()
        }
        initialItem: Item {
            StackView.visible: true
            enabled: StackView.status === StackView.Active
            StackView.onActivated: {
                window.restoreInboxScroll()
                inboxList.forceActiveFocus()
            }
            ListView {
                id: inboxList
                objectName: "inboxList"
                anchors.fill: parent
                clip: true
                ScrollBar.vertical: ScrollBar { }
                // Width changes reflow delegates; preserve the visible card and
                // its offset rather than jumping to the selected (possibly offscreen) card.
                onWidthChanged: {
                    if (!bundleModel) return
                    const anchor = bundleModel.captureAnchor()
                    Qt.callLater(function() {
                        if (!bundleModel) return
                        bundleModel.restoreAnchor(anchor, bundleModel.rows)
                    })
                }
                topMargin: window.edgeSpacing
                bottomMargin: window.edgeSpacing
                Component.onCompleted: forceActiveFocus()
                function captureLayoutMetrics() {
                    function find(item, name) {
                        if (item.objectName === name) return item
                        for (const child of item.children) {
                            const found = find(child, name)
                            if (found) return found
                        }
                        return null
                    }
                    const card = find(contentItem, "inboxCard")
                    const actions = card ? find(card, "inboxActions") : null
                    return ({
                        itemCount: count,
                        cardWidth: card ? card.width : -1,
                        cardX: card ? card.mapToItem(null, 0, 0).x : -1,
                        hasActions: actions !== null,
                        actionsX: actions ? actions.mapToItem(null, 0, 0).x : -1,
                        actionsWidth: actions ? actions.width : -1
                        , moreTargetHeight: actions ? actions.height : -1
                        , moreTargetWidth: actions ? actions.width : -1
                        , dragActive: window.dragCardId.length > 0
                        , dragOffset: window.dragOffset
                        , dropTarget: window.dragTargetIndex
                    })
                }
                function captureVisibleRange() {
                    // indexAt takes content coordinates and returns -1 over
                    // section headings, so scan inward from both viewport
                    // edges; a blank region yields -1 at that edge, which
                    // numeric contentY assertions cannot see.
                    let first = -1
                    for (let y = contentY + 8; y < contentY + height; y += 16) {
                        first = indexAt(24, y)
                        if (first >= 0) break
                    }
                    let last = -1
                    for (let y = contentY + height - 8; y > contentY; y -= 16) {
                        last = indexAt(24, y)
                        if (last >= 0) break
                    }
                    return ({ contentY: contentY, firstVisible: first, lastVisible: last })
                }
                Keys.onPressed: function(event) {
                    const page = Math.max(1, height * 0.85)
                    switch (event.key) {
                    case Qt.Key_Home: positionViewAtBeginning(); break
                    case Qt.Key_End: positionViewAtEnd(); break
                    case Qt.Key_PageUp: contentY = Math.max(0, contentY - page); break
                    case Qt.Key_PageDown: contentY = Math.max(0, Math.min(contentHeight - height, contentY + page)); break
                    case Qt.Key_Up: contentY = Math.max(0, contentY - 48); break
                    case Qt.Key_Down: contentY = Math.max(0, Math.min(contentHeight - height, contentY + 48)); break
                    default: return
                    }
                    event.accepted = true
                }
                WheelHandler {
                    target: null
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: function(event) {
                        const delta = event.pixelDelta.y !== 0 ? event.pixelDelta.y * 3 : event.angleDelta.y / 120 * 48
                        const top = inboxList.originY - inboxList.topMargin
                        const bottom = Math.max(top, inboxList.originY + inboxList.contentHeight - inboxList.height + inboxList.bottomMargin)
                        inboxList.contentY = Math.max(top, Math.min(bottom, inboxList.contentY - delta))
                        event.accepted = true
                    }
                }
                // Stable slots preserve viewport delegates on both reordering
                // and source removal; a numeric/array model resets them all.
                model: presentationModel
                ListModel { id: presentationModel }
                // Hidden bundle members must contribute neither height nor spacing.
                spacing: 0
                DelegateModel {
                    id: bundleModel
                    objectName: "bundlePresentation"
                    model: store
                    // A non-null delegate keeps DelegateModel subscribed to source
                    // inserts, removals and resets even though rows render below.
                    delegate: QtObject {}
                    property var rows: []
                    property var sourceEntries: []
                    // Read source roles without ever mutating DelegateModel's groups.
                    // Source/search changes publish the canonical order. Expansion
                    // changes visibility only, never row identity or source order.
                    function rebuildPresentation(refreshSource) {
                        const refresh = refreshSource !== false
                        const members = {}
                        const sections = refresh ? {} : window.bundleSections
                        const summaries = refresh ? {} : window.bundleSummaries
                        const entries = refresh ? [] : sourceEntries
                        const groups = []
                        for (let i = 0; i < (refresh ? items.count : entries.length); ++i) {
                            const source = refresh ? items.get(i).model : null
                            const entry = refresh ? {card: source.card, cardId: source.cardId, title: source.title,
                                senderPhoto: source.card.sender_has_photo ? store.cachedSenderPhoto(source.cardId) : ""} : entries[i]
                            if (refresh) entries.push(entry)
                            const card = entry.card
                            if (refresh && card.bundle_id && card.pinned_rank == null && card.section !== "pinned") {
                                const summary = summaries[card.bundle_id] || (summaries[card.bundle_id] = {accounts: [], senders: [], senderKeys: [], senderAddresses: [], important: 0, unpinned: 0, lastId: ""})
                                if (card.account_name && summary.accounts.indexOf(card.account_name) < 0) summary.accounts.push(card.account_name)
                                if (card.pinned_rank == null && card.section !== "pinned") {
                                    ++summary.unpinned
                                    if (card.important) ++summary.important
                                    if (card.unread) summary.unread = true
                                }
                                if (!summary.latestAt || (card.received_at && card.received_at > summary.latestAt)) {
                                    summary.latestAt = card.received_at || ""
                                    summary.latestTitle = entry.title || ""
                                }
                                const sender = window.mailSender(card)
                                const key = window.senderKey(card)
                                if (sender && key && summary.senderKeys.indexOf(key) < 0) {
                                    summary.senderKeys.push(key)
                                    summary.senders.push(sender)
                                    summary.senderAddresses.push(String(card.sender_address || "").trim())
                                }
                            }
                            if (card.bundle_leader === true) {
                                sections[card.bundle_id] = card.section
                                groups.push([entry])
                                const bucket = members[card.bundle_id] || (members[card.bundle_id] = [])
                                groups.push(bucket)
                            }
                            else if (card.bundle_leader === false) {
                                const bucket = members[card.bundle_id] || (members[card.bundle_id] = [])
                                bucket.push(entry)
                            } else groups.push([entry])
                        }
                        if (refresh) {
                            for (const bundle in summaries) {
                                const summary = summaries[bundle]
                                summary.hasDuplicateNames = false
                                const labels = summary.senders.map(function(name, i) {
                                    const duplicate = summary.senders.some(function(other, j) { return j !== i && other.toLowerCase() === name.toLowerCase() })
                                    if (duplicate && summary.senderAddresses[i]) summary.hasDuplicateNames = true
                                    return duplicate && summary.senderAddresses[i] ? name + " <" + summary.senderAddresses[i] + ">" : name
                                })
                                const visibleLabels = [...new Set(labels)]
                                summary.senderLabel = visibleLabels.slice(0, 2).join(", ") + (visibleLabels.length > 2 ? " +" + (visibleLabels.length - 2) : "")
                            }
                            sourceEntries = entries
                            window.bundleSections = sections
                        }
                        let ordered = [].concat(...groups)
                        // Sort ordinary mail only; manual/timed/pinned priorities stay
                        // source-owned. Keep each bundle together at its newest arrival.
                        const units = []
                        const bundleUnits = {}
                        for (const entry of ordered) {
                            if (entry.card.bundle_leader === false) continue
                            const unit = [entry]
                            units.push(unit)
                            if (entry.card.bundle_leader === true) bundleUnits[entry.card.bundle_id] = unit
                        }
                        for (const entry of ordered) {
                            if (entry.card.bundle_leader !== false) continue
                            const unit = bundleUnits[entry.card.bundle_id]
                            if (unit) unit.push(entry)
                        }
                        function ordinaryMail(unit) {
                            const card = unit[0].card
                            return card.source === "mail" && !card.timed && card.pinned_rank == null && card.section !== "pinned"
                        }
                        function arrival(unit) {
                            const card = unit[0].card
                            const summary = summaries[card.bundle_id]
                            return Date.parse(summary && summary.latestAt ? summary.latestAt : card.received_at) || 0
                        }
                        const mailSlots = {}
                        for (let i = 0; i < units.length; ++i) {
                            if (!ordinaryMail(units[i])) continue
                            const section = units[i][0].card.section
                            if (!mailSlots[section]) mailSlots[section] = []
                            mailSlots[section].push(i)
                        }
                        for (const section in mailSlots) {
                            const slots = mailSlots[section]
                            const sorted = slots.map(i => units[i]).sort((a, b) => arrival(b) - arrival(a))
                            for (let i = 0; i < slots.length; ++i) units[slots[i]] = sorted[i]
                        }
                        ordered = [].concat(...units)
                        if (window.searching) {
                            const matches = {}
                            const matchingBundles = {}
                            for (const entry of ordered) {
                                if (!window.matchesSearch(entry)) continue
                                matches[entry.cardId] = true
                                if (entry.card.bundle_id) matchingBundles[entry.card.bundle_id] = true
                            }
                            ordered = ordered.filter(entry => matches[entry.cardId] || (entry.card.bundle_leader === true && matchingBundles[entry.card.bundle_id]))
                        }
                        for (const bundle in summaries) summaries[bundle].lastId = ""
                        for (let i = 0; i < ordered.length; ++i) {
                            const entry = ordered[i]
                            if (entry.card.bundle_leader !== undefined && (i + 1 === ordered.length
                                    || ordered[i + 1].card.bundle_leader === undefined
                                    || ordered[i + 1].card.bundle_id !== entry.card.bundle_id))
                                summaries[entry.card.bundle_id].lastId = entry.cardId
                        }
                        // Publish only after lastId is ready: nested object writes
                        // do not notify the delegates' bundleSummary bindings.
                        window.bundleSummaries = refresh ? summaries : Object.assign({}, summaries)
                        const headings = {}
                        const dates = {}
                        const seenDates = {}
                        let previousSection = ""
                        for (const entry of ordered) {
                            const card = entry.card
                            if (card.bundle_leader === false && (window.searching ? window.searchCollapsedBundles[card.bundle_id] : !window.expandedBundles[card.bundle_id])) continue
                            // Expanded children share the head's date landmark.
                            if (card.bundle_leader === false) continue
                            const section = card.bundle_leader !== undefined ? sections[card.bundle_id] : card.section
                            headings[entry.cardId] = section !== previousSection
                            const summary = summaries[card.bundle_id]
                            const date = window.dateLandmark(card.bundle_leader === true && summary && summary.latestAt ? {received_at: summary.latestAt} : card)
                            const dateKey = section + ":" + date
                            if (date && !seenDates[dateKey]) {
                                dates[entry.cardId] = date
                                seenDates[dateKey] = true
                            }
                            previousSection = section
                        }
                        window.sectionStarts = headings
                        window.dateStarts = dates
                        const position = inboxList.contentY - inboxList.originY
                        const anchor = captureAnchor()
                        if (presentationModel.count > ordered.length)
                            presentationModel.remove(ordered.length, presentationModel.count - ordered.length)
                        rows = ordered
                        while (presentationModel.count < ordered.length)
                            presentationModel.append({slot: presentationModel.count})
                        inboxList.forceLayout()
                        if (!restoreAnchor(anchor, ordered))
                            inboxList.contentY = inboxList.originY + position
                        if (refresh && window.readerOpen && !entries.some(entry => entry.cardId === window.selectedCardId))
                            Qt.callLater(function() {
                                if (window.readerOpen && store.cardIds().indexOf(window.selectedCardId) < 0) window.closeReader()
                            })
                    }
                    // R68: keep the visual anchor across archive, Undo and snapshots.
                    // The first visible card stays at the same offset; if it is gone,
                    // the next surviving card from the old order takes its place.
                    function captureAnchor() {
                        if (!rows.length || inboxList.atYBeginning) return null
                        const top = inboxList.indexAt(inboxList.width / 2, inboxList.contentY + 1)
                        if (top < 0) return null
                        const item = inboxList.itemAtIndex(top)
                        if (!item) return null
                        const ids = []
                        for (let i = top; i < rows.length && ids.length < 64; ++i)
                            if (rows[i] && rows[i].cardId) ids.push(rows[i].cardId)
                        return {ids: ids, offset: item.y - inboxList.contentY}
                    }
                    function restoreAnchor(anchor, ordered) {
                        if (!anchor) return false
                        const index = {}
                        for (let i = 0; i < ordered.length; ++i) index[ordered[i].cardId] = i
                        for (const id of anchor.ids) {
                            const at = index[id]
                            if (at === undefined) continue
                            const card = ordered[at].card
                            if (card.bundle_leader === false && !window.expandedBundles[card.bundle_id] && !window.searching) continue
                            inboxList.positionViewAtIndex(at, ListView.Beginning)
                            const item = inboxList.itemAtIndex(at)
                            if (!item) return false
                            const maxY = inboxList.originY + Math.max(0, inboxList.contentHeight - inboxList.height)
                            inboxList.contentY = Math.max(inboxList.originY, Math.min(maxY, item.y - anchor.offset))
                            return true
                        }
                        return false
                    }
                    Component.onCompleted: rebuildPresentation()
                    onCountChanged: Qt.callLater(rebuildPresentation)
                }
                // DelegateModel's default property is a lazy delegate Component;
                // keep source notifications outside it so they are live immediately.
                Connections {
                    target: store
                    ignoreUnknownSignals: true
                    function onDataChanged() { Qt.callLater(bundleModel.rebuildPresentation) }
                    function onSenderPhotoChanged() { Qt.callLater(bundleModel.rebuildPresentation) }
                    function onRowsMoved() { Qt.callLater(bundleModel.rebuildPresentation) }
                    function onModelReset() { Qt.callLater(bundleModel.rebuildPresentation) }
                }
                delegate: Item {
                    required property int slot
                    readonly property var entry: bundleModel.rows[slot] || {card: {}, cardId: "", title: ""}
                    readonly property var card: entry.card
                    readonly property string cardId: entry.cardId
                    readonly property string title: entry.title
                    // Photo completion explicitly rebuilds this cache-backed presentation value.
                    readonly property string senderPhoto: entry.senderPhoto || ""
                    id: cardRow
                    readonly property bool selected: cardId === window.selectedCardId
                    readonly property string displaySection: card.bundle_leader !== undefined
                        ? (window.bundleSections[card.bundle_id] || card.section) : card.section
                    HoverHandler { id: rowHover }
                    readonly property bool lifted: window.dragCardId === cardId
                    readonly property bool bundled: !!card.bundle_id && card.section !== "pinned" && card.pinned_rank == null && !card.important
                    readonly property bool bundleExpanded: window.searching ? !window.searchCollapsedBundles[card.bundle_id] : !!window.expandedBundles[card.bundle_id]
                    readonly property bool bundleLeader: bundled && card.bundle_leader === true
                    readonly property var bundleSummary: window.bundleSummaries[card.bundle_id] || {accounts: [], senders: [], senderKeys: [], important: 0, unpinned: 0, lastId: cardId}
                    readonly property bool showMemberSender: !bundled || bundleSummary.senderKeys.length !== 1 || bundleSummary.senderKeys[0] !== window.senderKey(card)
                    readonly property bool showMemberAccount: !bundled || bundleSummary.accounts.length !== 1 || bundleSummary.accounts[0] !== card.account_name
                    readonly property bool lastMember: bundleSummary.lastId === cardId
                    readonly property var latestCard: bundleSummary.latestAt && (!card.received_at || bundleSummary.latestAt > card.received_at) ? Object.assign({}, card, {received_at: bundleSummary.latestAt}) : card
                    readonly property real bundleTextInset: window.compactInbox ? 56 : Math.max(48, Kirigami.Units.gridUnit * 3) + Kirigami.Units.smallSpacing
                    Keys.onLeftPressed: function(event) {
                        if (bundled && bundleExpanded) window.toggleBundle(card.bundle_id)
                        else event.accepted = false
                    }
                    Keys.onEscapePressed: function(event) {
                        if (bundled && bundleExpanded) window.toggleBundle(card.bundle_id)
                        else event.accepted = false
                    }
                    visible: !bundled || card.bundle_leader !== false || bundleExpanded
                    width: ListView.view.width
                    // A hidden slot has no content. On expansion give offscreen
                    // members the touch-row estimate until their real layout is
                    // needed, just as ListView estimates uninstantiated rows.
                    property real measuredHeight: 48 + 8
                    readonly property var heightInputs: [entry, width, window.themeFont, window.compactDensity,
                        window.cardGap, window.largeText, showMemberSender, showMemberAccount, bundleExpanded]
                    onHeightInputsChanged: measuredHeight = 48 + 8
                    height: !visible ? 0 : rowContent.item ? rowContent.item.implicitHeight : measuredHeight
                    z: lifted ? 10 : 0
                    // Retain cheap zero-height member slots, not hundreds of
                    // invisible controls/layouts when ListView scans a bundle.
                    Loader {
                        id: rowContent
                        width: parent.width
                        active: cardRow.visible && (!cardRow.bundled || cardRow.bundleLeader
                            || (window.layingOutBundle !== card.bundle_id
                                && cardRow.y < inboxList.contentY + inboxList.height + inboxList.cacheBuffer
                                && cardRow.y + 48 + 8 > inboxList.contentY - inboxList.cacheBuffer))
                        sourceComponent: Item {
                            id: rowVisual
                            width: rowContent.width
                            implicitHeight: sectionHeader.height + cardFrame.implicitHeight + (cardRow.bundled && cardRow.bundleExpanded && !cardRow.lastMember ? 0 : window.cardGap)
                            onImplicitHeightChanged: if (implicitHeight > 0) cardRow.measuredHeight = implicitHeight
                    property string registeredCardId: ""
                    property string registeredBundleId: ""
                    // Clear, never `delete`: rows re-register on every archive, and
                    // Qt 6.7 V4 crashes (SIGSEGV storing into a null member slot)
                    // once delete/re-add churn makes it rebuild these objects'
                    // internal class. Readers treat an undefined entry as absent.
                    function unregisterControls() {
                        if (window.cardHandles[registeredCardId] === dragHandle) window.cardHandles[registeredCardId] = undefined
                        if (window.captureActions[registeredCardId] === cardActions) window.captureActions[registeredCardId] = undefined
                        if (window.bundleOpeners[registeredBundleId] === bundleToggle) window.bundleOpeners[registeredBundleId] = undefined
                    }
                    function registerControls() {
                        unregisterControls()
                        if (!cardId) return
                        registeredCardId = cardId
                        registeredBundleId = bundleLeader ? card.bundle_id : ""
                        window.cardHandles[cardId] = dragHandle
                        window.captureActions[cardId] = cardActions
                        if (bundleLeader) window.bundleOpeners[card.bundle_id] = bundleToggle
                    }
                    Connections {
                        target: cardRow
                        function onCardIdChanged() { rowVisual.registerControls() }
                        function onBundleLeaderChanged() { rowVisual.registerControls() }
                    }
                    Component.onCompleted: registerControls()
                    Component.onDestruction: unregisterControls()
                    Rectangle { anchors.fill: parent; color: "#eef3f2"; visible: cardRow.lifted; radius: 8 }
                    Item {
                        id: sectionHeader
                        width: parent.width
                        height: window.sectionStarts[cardId] || window.dateStarts[cardId] ? sectionHeading.implicitHeight + (window.compactInbox ? 12 : 2 * window.edgeSpacing) : 0
                        visible: height > 0
                        Label {
                            id: sectionHeading
                            objectName: "dateLandmark-" + cardId
                            width: Math.min(parent.width - 2 * window.edgeSpacing, 1200)
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: parent.top
                            anchors.topMargin: window.compactInbox ? 6 : window.edgeSpacing
                            font.pointSize: window.compactInbox ? window.themeFont.pointSize - 2 * window.fontScaleFactor : window.themeFont.pointSize
                            text: (window.sectionStarts[cardId] ? (cardRow.displaySection === "pinned" ? qsTr("Pinned") : cardRow.displaySection === "now" ? qsTr("Now") : cardRow.displaySection === "later" ? qsTr("Later") : qsTr("Missed")) : "")
                                + (window.sectionStarts[cardId] && window.dateStarts[cardId] ? " · " : "") + (window.dateStarts[cardId] || "")
                            font.family: window.themeFont.family
                            color: window.mutedInk
                            padding: 0
                        }
                    }
                    Frame {
                        id: cardFrame
                        objectName: "inboxCard"
                        width: Math.min(parent.width - 2 * window.edgeSpacing, 1200)
                        x: (parent.width - width) / 2
                        y: sectionHeader.height + (cardRow.lifted ? window.dragOffset : 0)
                        padding: window.edgeSpacing
                        topPadding: cardRow.bundled && !cardRow.bundleLeader ? 4 : window.compactDensity ? (window.phoneTypography ? 3 : 6) : 12
                        bottomPadding: cardRow.bundled && !cardRow.bundleLeader ? 4 : window.compactDensity ? (window.phoneTypography ? 3 : 6) : 12
                        rightPadding: window.compactInbox ? 0 : window.edgeSpacing
                        background: Rectangle {
                            color: cardRow.lifted ? "#e4efed" : cardRow.selected ? "#e7f1ee" : cardRow.bundled && !cardRow.bundleLeader ? "#f7faf9" : window.surface
                            border.color: cardRow.selected || cardText.activeFocus || bundleToggle.activeFocus || archiveBundle.activeFocus || bundleOptions.activeFocus || cardRow.lifted ? window.accent : cardRow.bundled ? "#cbded8" : "#edf0ef"
                            border.width: cardRow.bundled && cardRow.bundleExpanded ? 0 : cardRow.selected || cardText.activeFocus || bundleToggle.activeFocus || archiveBundle.activeFocus || bundleOptions.activeFocus ? 2 : 1
                            radius: cardRow.bundled && cardRow.bundleExpanded ? 0 : Kirigami.Units.cornerRadius
                            // Adjacent delegates paint the sides of one group, not
                            // individual cards. Only its first/last row closes it.
                            Rectangle { x: 0; width: 1; height: parent.height; color: "#cbded8"; visible: cardRow.bundled && cardRow.bundleExpanded }
                            Rectangle { x: parent.width - 1; width: 1; height: parent.height; color: "#cbded8"; visible: cardRow.bundled && cardRow.bundleExpanded }
                            Rectangle { width: parent.width; height: 1; color: "#cbded8"; visible: cardRow.bundled && cardRow.bundleExpanded && cardRow.bundleLeader }
                            Rectangle { y: parent.height - 1; width: parent.width; height: 1; color: "#cbded8"; visible: cardRow.bundled && cardRow.bundleExpanded && cardRow.lastMember }
                            Rectangle {
                                x: window.edgeSpacing + cardRow.bundleTextInset
                                width: parent.width - x - window.edgeSpacing
                                height: 1
                                color: "#e0e9e6"
                                visible: cardRow.bundled && cardRow.bundleExpanded && !cardRow.bundleLeader
                            }
                            Rectangle {
                                objectName: "bundleRail"
                                x: window.edgeSpacing + 24
                                y: cardRow.bundleLeader ? cardFrame.topPadding + bundleDivider.y : 0
                                width: 3
                                height: parent.height - y - (cardRow.lastMember ? window.edgeSpacing : 0)
                                color: "#cbded8"
                                visible: cardRow.bundled && cardRow.bundleExpanded
                            }
                        }
                        contentItem: ColumnLayout {
                            spacing: 0
                            GridLayout {
                                visible: cardRow.bundleLeader
                                Layout.fillWidth: true
                                Layout.minimumHeight: window.compactDensity ? 0 : 84
                                columnSpacing: Kirigami.Units.smallSpacing
                                rowSpacing: Kirigami.Units.smallSpacing
                                columns: 2
                                Button {
                                    id: bundleToggle
                                    objectName: "bundleToggle-" + cardId
                                    Layout.row: 0
                                    Layout.column: 0
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    implicitHeight: Math.max(window.tapTarget, contentItem.implicitHeight)
                                    padding: 0
                                    leftPadding: 0
                                    rightPadding: 0
                                    topPadding: 0
                                    bottomPadding: 0
                                    focusPolicy: Qt.StrongFocus
                                    text: window.bundleTitle(card)
                                    icon.name: cardRow.bundleExpanded ? "arrow-down" : "arrow-right"
                                    Accessible.name: (cardRow.bundleExpanded ? qsTr("Collapse %1, %n email", "", card.bundle_member_count || 0) : qsTr("Expand %1, %n email", "", card.bundle_member_count || 0)).arg(text)
                                    background: Rectangle {
                                        color: bundleToggle.down ? "#e7f1ee" : bundleToggle.hovered ? "#f3f7f6" : "transparent"
                                        radius: Kirigami.Units.cornerRadius
                                        border.width: bundleToggle.visualFocus ? 2 : 0
                                        border.color: window.accent
                                    }
                                    contentItem: ColumnLayout {
                                        spacing: window.compactInbox ? 2 : Kirigami.Units.smallSpacing
                                        GridLayout {
                                            Layout.fillWidth: true
                                            columnSpacing: Kirigami.Units.smallSpacing
                                            rowSpacing: Kirigami.Units.smallSpacing
                                            columns: window.compactInbox ? 1 : 4
                                            Item {
                                                visible: !window.compactInbox
                                                implicitWidth: Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                                Kirigami.Icon { anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; source: bundleToggle.icon.name; color: window.ink; isMask: true; width: Kirigami.Units.iconSizes.smallMedium; height: width }
                                            }
                                            Label { objectName: "bundleTitleLabel-" + cardId; Layout.leftMargin: window.compactInbox ? cardRow.bundleTextInset : 0; text: bundleToggle.text; color: cardRow.bundleSummary.unread ? window.ink : window.mutedInk; font.family: window.themeFont.family; font.pointSize: window.titlePointSize; font.bold: !!cardRow.bundleSummary.unread; wrapMode: Text.WordWrap; maximumLineCount: window.largeText ? Infinity : 2; elide: Text.ElideRight; Layout.fillWidth: true; Layout.minimumWidth: 0 }
                                            Rectangle {
                                                visible: (card.bundle_member_count || 0) >= 2
                                                Layout.row: window.compactInbox ? 1 : 0
                                                Layout.column: window.compactInbox ? 0 : 2
                                                Layout.leftMargin: window.compactInbox ? cardRow.bundleTextInset : 0
                                                Layout.alignment: Qt.AlignLeft | Qt.AlignTop
                                                implicitWidth: countLabel.implicitWidth + (window.compactInbox ? 10 : 16)
                                                implicitHeight: countLabel.implicitHeight + (window.compactInbox ? 4 : 8)
                                                radius: Kirigami.Units.cornerRadius
                                                color: "#e7f1ee"
                                                Label { id: countLabel; objectName: "bundleMemberCount-" + cardId; anchors.centerIn: parent; text: window.emailCountText(card.bundle_member_count || 0); color: window.ink; font.family: window.themeFont.family; font.pointSize: window.metaPointSize }
                                            }
                                            Item { visible: !window.compactInbox; Layout.fillWidth: true }
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.leftMargin: cardRow.bundleTextInset
                                            spacing: Kirigami.Units.smallSpacing
                                            Label {
                                                objectName: "bundleAccountLabel-" + cardId
                                                text: cardRow.bundleSummary.senderLabel || bundleToggle.text
                                                color: cardRow.bundleSummary.unread ? window.ink : window.mutedInk
                                                font.family: window.themeFont.family
                                                font.weight: cardRow.bundleSummary.unread ? Font.Bold : Font.Normal
                                                font.pointSize: window.metaPointSize
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                wrapMode: Text.WrapAnywhere
                                                elide: Text.ElideNone
                                            }
                                            Label {
                                                objectName: "bundleAccountIndicator-" + cardId
                                                text: cardRow.bundleSummary.accounts.length > 1 ? qsTr("%n account", "", cardRow.bundleSummary.accounts.length) : window.accountLabel(cardRow.bundleSummary.accounts[0] || "")
                                                visible: text.length > 0
                                                color: window.mutedInk
                                                font.family: window.themeFont.family
                                                font.pointSize: window.metaPointSize
                                                Accessible.name: cardRow.bundleSummary.accounts.join(", ")
                                                ToolTip.text: Accessible.name
                                                ToolTip.visible: accountHover.hovered
                                                HoverHandler { id: accountHover }
                                                wrapMode: Text.WrapAnywhere
                                                Layout.maximumWidth: Math.max(1, (bundleToggle.width - cardRow.bundleTextInset) / 2)
                                                Layout.preferredWidth: Math.min(implicitWidth, Layout.maximumWidth)
                                            }
                                        }
                                        Label {
                                            objectName: "bundleLatestLabel-" + cardId
                                            text: window.cleanPreview(card.snippet) || (cardRow.bundleSummary.latestTitle !== bundleToggle.text ? (cardRow.bundleSummary.latestTitle || title) : "")
                                            visible: !cardRow.bundleExpanded && text.length > 0
                                            color: window.mutedInk
                                            font.family: window.themeFont.family
                                            Layout.fillWidth: true
                                            leftPadding: cardRow.bundleTextInset
                                            wrapMode: window.compactInbox ? Text.NoWrap : Text.Wrap
                                            font.pointSize: window.bodyPointSize
                                            maximumLineCount: window.compactInbox ? 1 : Infinity
                                            elide: Text.ElideRight
                                        }
                                        Label {
                                            visible: cardRow.bundleSummary.important > 0
                                            text: qsTr("%n important email stays separate", "", cardRow.bundleSummary.important) + "; " + qsTr("archive includes all %n unpinned email", "", cardRow.bundleSummary.unpinned)
                                            objectName: "importantDisclosure-" + cardId
                                            color: window.mutedInk
                                            font: window.themeFont
                                            Layout.fillWidth: true
                                            leftPadding: cardRow.bundleTextInset
                                            wrapMode: Text.Wrap
                                        }
                                    }
                                    // R67: the bundle's shared identity avatar leads the head on phones
                                    // and desktop alike (shown once per bundle, R36). Desktop shares the
                                    // leading column with the R36 chevron, so it uses R67's compact 28dp
                                    // circle while the chevron icon keeps the column's right side.
                                    SenderAvatar {
                                        x: window.compactInbox ? 8 : 0
                                        y: 2
                                        width: window.compactInbox ? 32 : 28
                                        height: width
                                        name: (cardRow.bundleSummary.senders || [])[0] || bundleToggle.text
                                        // R67: head card's cached Google photo; "" keeps initials.
                                        photoSource: cardRow.senderPhoto
                                    }
                                    onClicked: window.toggleBundle(card.bundle_id)
                                    Keys.onReturnPressed: clicked()
                                    Keys.onEnterPressed: clicked()
                                    Keys.onRightPressed: { if (!cardRow.bundleExpanded) window.toggleBundle(card.bundle_id) }
                                    Keys.onLeftPressed: { if (cardRow.bundleExpanded) window.toggleBundle(card.bundle_id) }
                                    Keys.onEscapePressed: { if (cardRow.bundleExpanded) window.toggleBundle(card.bundle_id) }
                                }
                                ColumnLayout {
                                    Layout.row: 0
                                    Layout.column: 1
                                    Layout.alignment: Qt.AlignTop
                                    Layout.preferredWidth: window.compactInbox ? 96 : 120
                                    Layout.minimumWidth: window.compactInbox ? 96 : 120
                                    Layout.maximumWidth: window.compactInbox ? 96 : 120
                                    spacing: window.compactInbox ? 0 : Kirigami.Units.smallSpacing
                                    Label {
                                        objectName: "bundleDate-" + cardId
                                        text: window.mailArrival(cardRow.latestCard)
                                        visible: text.length > 0
                                        color: window.mutedInk
                                        font.pointSize: window.compactInbox ? window.themeFont.pointSize - 2 * window.fontScaleFactor : window.themeFont.pointSize
                                        Layout.fillWidth: true
                                        Layout.rightMargin: (48 - window.actionIconSize) / 2
                                        horizontalAlignment: Text.AlignRight
                                    }
                                    GridLayout {
                                        // Match the single-mail trailing action column.
                                        Layout.alignment: Qt.AlignRight
                                        columns: 2
                                        layoutDirection: window.compactInbox ? Qt.RightToLeft : Qt.LeftToRight
                                        rowSpacing: 0
                                        columnSpacing: window.compactInbox ? 0 : Kirigami.Units.smallSpacing
                                ToolButton {
                                    id: archiveBundle
                                    objectName: "archiveBundle-" + cardId
                                    text: qsTr("Archive bundle")
                                    icon.name: "mail-archive"
                                    icon.color: window.ink
                                    icon.width: window.actionIconSize
                                    icon.height: window.actionIconSize
                                    display: AbstractButton.IconOnly
                                    Layout.minimumWidth: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    Layout.preferredWidth: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    Layout.maximumWidth: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    implicitHeight: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    Accessible.name: qsTr("Archive bundle")
                                    Accessible.description: qsTr("Archives all %n unpinned email; pinned cards stay open", "", cardRow.bundleSummary.unpinned)
                                    ToolTip.text: Accessible.name
                                    ToolTip.visible: hovered
                                    background: Rectangle {
                                        radius: Kirigami.Units.cornerRadius
                                        color: parent.down ? "#e7f1ee" : parent.hovered ? "#f3f7f6" : "transparent"
                                        border.width: parent.visualFocus ? 2 : 0
                                        border.color: window.accent
                                    }
                                    onClicked: window.archiveBundle(card.bundle_id)
                                }
                                ToolButton {
                                    id: bundleOptions
                                    objectName: "bundleOptions-" + cardId
                                    text: qsTr("Bundle details")
                                    icon.name: "overflow-menu"
                                    icon.color: window.ink
                                    icon.width: window.actionIconSize
                                    icon.height: window.actionIconSize
                                    display: AbstractButton.IconOnly
                                    implicitWidth: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    implicitHeight: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    Accessible.name: text
                                    ToolTip.text: text
                                    ToolTip.visible: hovered
                                    onClicked: { bundleDetailsLoader.active = true; bundleDetailsLoader.item.open() }
                                    // Built on first open: a Menu per row slowed creating every inbox row.
                                    Loader {
                                        id: bundleDetailsLoader
                                        active: false
                                        sourceComponent: Component {
                                            Menu {
                                                parent: bundleOptions
                                                id: bundleDetails
                                                width: 320
                                                // Trigger-local anchoring like the neighbor headerMenu:
                                                // parent is the trigger item, so x/y are trigger-relative.
                                                x: parent.width - width
                                                y: parent.height + 8
                                                background: Rectangle { color: window.surface; border.color: "#dce5e3"; radius: Kirigami.Units.cornerRadius }
                                                MenuItem { text: card.bundle_title || window.bundleTitle(card); enabled: false; width: bundleDetails.width; contentItem: Label { text: parent.text; color: window.ink; wrapMode: Text.Wrap; maximumLineCount: 2; elide: Text.ElideRight; verticalAlignment: Text.AlignVCenter } }
                                                MenuItem { text: cardRow.bundleSummary.accounts.join(", "); enabled: false; width: bundleDetails.width; contentItem: Label { text: parent.text; color: window.mutedInk; wrapMode: Text.Wrap; maximumLineCount: 2; elide: Text.ElideRight; verticalAlignment: Text.AlignVCenter } }
                                                MenuItem {
                                                    objectName: "bundleSpam-" + cardId
                                                    text: qsTr("Mark bundle as spam · %1").arg(cardRow.bundleSummary.accounts.join(", "))
                                                    icon.name: "mail-mark-junk"
                                                    Accessible.name: text
                                                    implicitHeight: Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                                    onTriggered: {
                                                        const operation = window.cardStore.enqueueOp(cardId, "bundle_spam", {bundle_id: card.bundle_id})
                                                        if (operation) window.showArchiveUndo(operation, "spam")
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                    }
                                }
                            }
                            Rectangle { id: bundleDivider; Layout.fillWidth: true; implicitHeight: 1; color: "#e0e9e6"; visible: cardRow.bundleLeader && cardRow.bundleExpanded }
                            GridLayout {
                                columns: 3
                                Layout.leftMargin: cardRow.bundled ? cardRow.bundleTextInset : 0
                                visible: !cardRow.bundleLeader || cardRow.bundleExpanded
                                Layout.fillWidth: true
                                Layout.minimumHeight: window.compactDensity ? 0 : 84
                                Layout.topMargin: cardRow.bundleLeader ? Kirigami.Units.smallSpacing : 0
                                columnSpacing: window.compactInbox ? 8 : Kirigami.Units.smallSpacing
                                rowSpacing: 0
                                ToolButton {
                                    id: dragHandle
                                    objectName: "reorderHandle-" + cardId
                                    Layout.row: 0
                                    Layout.column: 0
                                    // R63: only eligible nonmail avatars are reorder handles;
                                    // mail avatars remain visible and pass travel to scrolling.
                                    Layout.alignment: Qt.AlignTop
                                    // Layouts snap to whole item px; round the shared floor up, never down.
                                    Layout.minimumWidth: window.compactInbox ? Math.ceil(window.tapTarget) : -1
                                    Layout.preferredWidth: window.compactInbox ? Math.ceil(window.tapTarget) : -1
                                    Layout.maximumWidth: window.compactInbox ? Math.ceil(window.tapTarget) : Infinity
                                    visible: !cardRow.bundled
                                    implicitWidth: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    implicitHeight: window.compactInbox ? Math.ceil(window.tapTarget) : Math.max(Math.ceil(window.tapTarget), Kirigami.Units.gridUnit * 3)
                                    // Loaded only where shown: collapsed bundle members stay cheap (scrollresilience).
                                    // R67: the sender avatar leads the row on phones and desktop alike;
                                    // bundled members stay gated so the shared identity is shown once on
                                    // the bundle head (R36). Only eligible nonmail rows show
                                    // R38's named move icon at the right.
                                    Loader {
                                        anchors.verticalCenter: parent.verticalCenter
                                        x: window.compactInbox ? (parent.width - width) / 2 : 0
                                        active: cardRow.visible && !cardRow.bundled
                                        sourceComponent: SenderAvatar {
                                            width: window.compactInbox ? 32 : 28
                                            height: width
                                            name: card.source === "mail" ? window.mailSender(card) : window.cardKindLabel(card)
                                            // R67: cached Google photo for mail senders; "" keeps initials.
                                            photoSource: cardRow.senderPhoto
                                        }
                                    }
                                    readonly property bool pinned: card.pinned_rank != null || card.section === "pinned"
                                    readonly property bool mail: card.source === "mail"
                                    readonly property bool reorderable: !mail && (pinned || !card.timed)
                                    // Mail is arrival-ordered; nonmail timed rows retain R30 anchoring.
                                    opacity: 1.0

                                    // The list-level surface keeps the pointer throughout
                                    // the drag, beyond this handle's hit target.
                                    // Eligible nonmail rows share the avatar and desktop move icon;
                                    // mail retains only its sender identity, never a move affordance.
                                    leftPadding: window.compactInbox ? Kirigami.Units.smallSpacing : 30
                                    rightPadding: window.compactInbox ? Kirigami.Units.smallSpacing : 2
                                    display: AbstractButton.IconOnly
                                    icon.name: window.compactInbox || mail ? "" : "transform-move"
                                    icon.width: Kirigami.Units.iconSizes.smallMedium
                                    icon.height: Kirigami.Units.iconSizes.smallMedium
                                    icon.color: window.ink

                                    Accessible.name: mail ? qsTr("Sender") : qsTr("Drag to reorder")
                                    Accessible.description: mail ? qsTr("Mail follows arrival order") : reorderable ? qsTr("Hold and drag to a new position") : qsTr("Position is fixed by pin or time")
                                    Accessible.role: Accessible.Button
                                    // A popup tooltip would cancel the pressed drag surface;
                                    // the named icon and cursor carry the affordance instead.
                                    HoverHandler { cursorShape: dragHandle.reorderable ? Qt.OpenHandCursor : Qt.ArrowCursor }
                                }
                                ColumnLayout {
                                    id: cardText
                                    objectName: "openCard-" + cardId
                                    Layout.row: 0
                                    Layout.column: 1
                                    Layout.columnSpan: 1
                                    function openCard() {
                                        cardActions.readCachedRequested()
                                    }
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Button
                                    Accessible.name: qsTr("Open %1").arg(title)
                                    Keys.onReturnPressed: openCard()
                                    Keys.onSpacePressed: openCard()
                                    // R63: stationary mail holds open actions on release;
                                    // held travel must remain a scroll, not open a sheet first.
                                    TapHandler {
                                        property bool heldMail: false
                                        property point pressScenePosition
                                        onPressedChanged: if (pressed) {
                                            heldMail = false
                                            pressScenePosition = point.scenePosition
                                        }
                                        onGrabChanged: function(transition, eventPoint) {
                                            // Flickable cancellation is not a stationary release.
                                            if ((transition === PointerDevice.UngrabPassive
                                                 || transition === PointerDevice.UngrabExclusive)
                                                    && heldMail
                                                    && Math.abs(eventPoint.scenePosition.x - pressScenePosition.x) < 8
                                                    && Math.abs(eventPoint.scenePosition.y - pressScenePosition.y) < 8) {
                                                heldMail = false
                                                cardActions.clicked()
                                            }
                                        }
                                        onTapped: if (!heldMail) cardText.openCard()
                                        onLongPressed: {
                                            if (card.source === "mail") heldMail = true
                                            else cardActions.clicked()
                                        }
                                    }
                                    HoverHandler { cursorShape: cardText.activeFocusOnTab ? Qt.PointingHandCursor : Qt.ArrowCursor }
                                    Keys.onPressed: function(event) {
                                        if (event.key === Qt.Key_Delete) {
                                            cardActions.primaryAction()
                                            event.accepted = true
                                        }
                                    }
                                    Shortcut {
                                        sequence: StandardKey.Delete
                                        enabled: cardText.activeFocus
                                        onActivated: cardActions.primaryAction()
                                    }
                                    // GridLayout rounds fractional item-px minimums; preserve the dp floor.
                                    Layout.minimumHeight: Math.ceil(window.tapTarget)
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 0
                                    Layout.alignment: Qt.AlignTop
                                    spacing: window.compactInbox ? 2 : Kirigami.Units.smallSpacing
                                    Kirigami.Heading {
                                        objectName: "mailTitle-" + cardId
                                        text: title
                                        color: card.source === "mail" && !card.unread ? window.mutedInk : window.ink
                                        level: 4
                                        // Same as Kirigami's level-4 size without a per-row Theme object.
                                        font.pointSize: window.titlePointSize
                                        font.weight: card.source === "mail" ? (card.unread ? Font.Bold : Font.Normal) : Font.DemiBold
                                        wrapMode: window.compactInbox || !window.compactDensity || window.largeText ? Text.Wrap : Text.NoWrap
                                        maximumLineCount: window.largeText ? Infinity : window.compactInbox && cardRow.bundled ? 3 : window.compactInbox || !window.compactDensity ? 2 : 1
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                    RowLayout {
                                        objectName: "mailContext-" + cardId
                                        visible: card.source === "mail" && ((cardRow.showMemberSender && mailSenderLabel.text.length > 0) || (cardRow.showMemberAccount && mailAccountLabel.text.length > 0))
                                        Layout.fillWidth: true
                                        spacing: Kirigami.Units.smallSpacing
                                        Label {
                                            id: mailSenderLabel
                                            objectName: "mailSender-" + cardId
                                            readonly property bool sharedName: cardRow.bundleSummary.senders.filter(function(s) { return s.toLowerCase() === window.mailSender(card).toLowerCase() }).length > 1
                                            text: {
                                                const name = window.mailSender(card)
                                                const address = String(card.sender_address || "").trim()
                                                return sharedName && address ? name + " <" + address + ">" : name
                                            }
                                            visible: text.length > 0 && cardRow.showMemberSender
                                            color: card.unread ? window.ink : window.mutedInk
                                            font.family: window.themeFont.family
                                            font.weight: card.unread ? Font.Bold : Font.Normal
                                            font.pointSize: window.metaPointSize
                                            wrapMode: Text.WrapAnywhere
                                            elide: Text.ElideNone
                                            Layout.minimumWidth: 0
                                            Layout.fillWidth: window.compactInbox
                                            // R67: every displayed sender identity line carries its avatar.
                                            // A bundled member that shows its own sender name (R36 keeps
                                            // shared identity on the head) gets that sender's circle beside
                                            // the text; standalone rows keep their existing handle avatar.
                                            // Purely visual: the circle hangs in the row's existing leading
                                            // gutter, so member indent, row height and drag semantics (R38
                                            // keeps the member reorder handle hidden) are untouched.
                                            Loader {
                                                objectName: "memberSenderAvatar-" + cardId
                                                anchors.right: parent.left
                                                anchors.rightMargin: Kirigami.Units.smallSpacing
                                                anchors.verticalCenter: parent.verticalCenter
                                                active: cardRow.visible && cardRow.bundled && mailSenderLabel.visible
                                                sourceComponent: SenderAvatar {
                                                    width: window.compactInbox ? 32 : 28
                                                    height: width
                                                    name: window.mailSender(card)
                                                    // R67: cached Google photo; "" keeps initials.
                                                    photoSource: cardRow.senderPhoto
                                                }
                                            }
                                        }
                                        Label {
                                            id: mailAccountLabel
                                            objectName: "mailAccount-" + cardId
                                            text: window.accountLabel(card.account_name || "")
                                            Accessible.name: card.account_name || ""
                                            ToolTip.text: Accessible.name
                                            ToolTip.visible: mailAccountHover.hovered
                                            HoverHandler { id: mailAccountHover }
                                            visible: text.length > 0 && cardRow.showMemberAccount
                                            color: window.mutedInk
                                            font.family: window.themeFont.family
                                            font.pointSize: window.metaPointSize
                                            wrapMode: Text.WrapAnywhere
                                            Layout.maximumWidth: Math.max(1, cardText.width / 2)
                                            Layout.preferredWidth: Math.min(implicitWidth, Layout.maximumWidth)
                                        }
                                    }
                                    Label {
                                        objectName: "sourceLabel-" + cardId
                                        text: window.cardKindLabel(card) + (card.account_name ? " · " + card.account_name : "")
                                        visible: card.source !== "mail"
                                        color: window.mutedInk
                                        font.family: window.themeFont.family
                                        font.pointSize: window.metaPointSize
                                        wrapMode: window.compactInbox ? Text.NoWrap : Text.Wrap
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                    Label {
                                        objectName: "mailSnippet-" + cardId
                                        text: card.source === "mail" ? window.cleanPreview(card.snippet) : (card.summary || "")
                                        visible: text.length > 0
                                        color: window.mutedInk
                                        font.family: window.themeFont.family
                                        font.pointSize: window.bodyPointSize
                                        textFormat: Text.PlainText
                                        wrapMode: window.largeText || card.source !== "mail" ? Text.Wrap : Text.NoWrap
                                        // Large platform text reflows instead of clipping the content.
                                        maximumLineCount: window.largeText || card.source !== "mail" ? 2 : 1
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                    Label { text: card.note || ""; color: window.mutedInk; visible: text.length > 0; font.italic: true; wrapMode: Text.Wrap; maximumLineCount: window.compactInbox ? 2 : Infinity; elide: Text.ElideRight; Layout.fillWidth: true }
                                    Label { text: window.clock(card); visible: text.length > 0; color: window.mutedInk; font: window.themeFont }
                                }
                                ColumnLayout {
                                    Layout.row: 0
                                    Layout.column: 2
                                    Layout.alignment: Qt.AlignTop
                                    Layout.preferredWidth: window.compactInbox ? 96 : Math.max(120, Kirigami.Units.gridUnit * 6)
                                    Layout.minimumWidth: window.compactInbox ? 96 : Math.max(120, Kirigami.Units.gridUnit * 6)
                                    Layout.maximumWidth: window.compactInbox ? 96 : Math.max(120, Kirigami.Units.gridUnit * 6)
                                    spacing: window.compactInbox ? 0 : Kirigami.Units.smallSpacing
                                    Label {
                                        objectName: "mailDate-" + cardId
                                        text: window.mailArrival(card)
                                        visible: card.source === "mail" && text.length > 0
                                        color: window.mutedInk
                                        font.pointSize: window.compactInbox ? window.themeFont.pointSize - 2 * window.fontScaleFactor : window.themeFont.pointSize
                                        Layout.fillWidth: true
                                        Layout.rightMargin: (48 - window.actionIconSize) / 2
                                        horizontalAlignment: Text.AlignRight
                                    }
                                    GridLayout {
                                        // R63: phones keep one narrow overflow beside the archive; no resting icon row.
                                        Layout.alignment: Qt.AlignRight
                                        columns: 2
                                        layoutDirection: window.compactInbox ? Qt.RightToLeft : Qt.LeftToRight
                                        rowSpacing: 0
                                        columnSpacing: window.compactInbox ? 0 : Kirigami.Units.smallSpacing
                                ToolButton {
                                    objectName: "doneButton-" + cardId
                                    text: card.source === "mail" || card.source === "journal" ? qsTr("Archive") : qsTr("Done")
                                    icon.name: card.source === "mail" ? "mail-archive" : "dialog-ok"
                                    icon.width: window.actionIconSize
                                    icon.height: window.actionIconSize
                                    icon.color: window.ink
                                    display: AbstractButton.IconOnly
                                    implicitWidth: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    implicitHeight: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    opacity: 1
                                    Accessible.name: cardActions.primaryName
                                    ToolTip.text: Accessible.name
                                    ToolTip.visible: hovered || visualFocus
                                    onClicked: cardActions.primaryAction()
                                }
                                Litterbox.CardActions {
                                    id: cardActions
                                    objectName: "inboxActions"
                                    implicitWidth: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    implicitHeight: window.compactInbox ? window.tapTarget : Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                                    icon.width: window.compactInbox ? 16 : 20
                                    icon.height: window.compactInbox ? 16 : 20
                                    store: window.cardStore
                                    cardKey: cardId
                                    source: card.source || ""
                                    sourceLabel: window.cardStore.sourceLabel(card)
                                    hasBody: !!card.has_body
                                    bundleId: card.bundle_id || ""
                                    pinnedRank: card.pinned_rank
                                    cardTitle: title
                                    accountName: card.account_name || ""
                                    canOpenSource: !!card.source_url
                                    onCardHandled: function(operation, action) {
                                        const next = operation && action === "archive"
                                            ? window.captureArchiveContinuation(cardId) : null
                                        if (operation) window.showArchiveUndo(operation, action)
                                        if (next) next()
                                    }
                                    onNoteRequested: { noteDialog.cardId = cardId; noteField.text = card.note || ""; noteDialog.open() }
                                    journalDeleteLabel: qsTr("Delete")
                                    onDeleteRequested: {
                                        deleteJournalDialog.cardId = cardId
                                        deleteJournalDialog.open()
                                    }
                                    onOpenRequested: {
                                        if (card.source_url) Qt.openUrlExternally(card.source_url)
                                    }
                                    onReadCachedRequested: window.openReaderEntry(entry)
                                }
                                    }
                                }
                            }
                        }
                    }
                    // Keep overlays outside the Frame so its height follows only its content.
                    Rectangle {
                        objectName: "dropIndicator"
                        visible: window.dragCardId.length > 0 && window.dragCardId !== cardId && window.cardIdAt(window.dragTargetIndex) === cardId
                        anchors.top: cardFrame.top
                        anchors.left: cardFrame.left
                        anchors.right: cardFrame.right
                        height: 2
                        color: window.themeHighlight
                        z: 1
                    }
                        }
                    }
                }
            }

            Item {
                objectName: "inboxEmptyState"
                anchors.fill: parent
                visible: inboxList.count === 0
                // Keep the empty state in normal content order, below popup
                // overlays; lifting it above the list also covers menu rows.
                ColumnLayout {
                    anchors.centerIn: parent
                    width: Math.min(parent.width - 2 * window.edgeSpacing, 420)
                    spacing: Kirigami.Units.mediumSpacing
                    Kirigami.Icon {
                        objectName: "inboxEmptyIcon"
                        source: "dialog-ok"
                        color: window.accent
                        // Composite the icon within its own content layer so
                        // its render node cannot paint over popup overlays.
                        layer.enabled: true
                        implicitWidth: Kirigami.Units.iconSizes.large
                        implicitHeight: implicitWidth
                        Layout.alignment: Qt.AlignHCenter
                    }
                    Kirigami.Heading {
                        text: window.searching ? qsTr("No matching cards") : qsTr("You're all caught up")
                        color: window.ink
                        level: 3
                        font.family: window.themeFont.family
                        font.pointSize: window.themeFont.pointSize * 1.15
                        horizontalAlignment: Text.AlignHCenter
                        Layout.fillWidth: true
                    }
                    Label {
                        text: window.searching ? qsTr("Try another subject, sender, account or source, or clear the search to return to your inbox.") : qsTr("New cards will appear here. Add a private note or task whenever you need one.")
                        color: window.mutedInk
                        wrapMode: Text.Wrap
                        horizontalAlignment: Text.AlignHCenter
                        Layout.fillWidth: true
                    }
                    Button {
                        text: window.searching ? qsTr("Clear search") : qsTr("Add card")
                        icon.name: window.searching ? "edit-clear" : "list-add"
                        implicitHeight: Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                        Layout.alignment: Qt.AlignHCenter
                        onClicked: {
                            if (window.searching) { window.searchQuery = ""; inboxSearch.clear(); inboxList.forceActiveFocus() }
                            else createDialog.open()
                        }
                    }
                }
            }
            // The accepting surface for the reorder drag. It must be as tall as the drag
            // travel: under delivered pointer events a pressed item stops receiving the
            // pointer as soon as it leaves its own 32px bounds, so a handle-sized press
            // target can never drive a reorder (probe15). It is confined to the handle
            // column instead of covering the list, so it covers no button, no card
            // action and no card body and those keep working unchanged (a full-area
            // surface was measured to swallow a Controls button click, probe17); a
            // press that is not on a reorderable handle is not accepted.
            MouseArea {
                id: reorderSurface
                objectName: "reorderSurface"
                property string draggingId: ""
                property real pressY: 0
                property real pointerY: 0
                property bool moved: false
                // R56/R63: a touch press on the avatar handle only scrolls until it is
                // held; the reorder arms on press-and-hold. Mouse presses drag at once.
                property bool touchPending: false
                property real touchLastY: 0
                pressAndHoldInterval: 400
                function updateTarget() {
                    const point = mapToItem(inboxList, 24, pointerY)
                    const target = inboxList.indexAt(point.x, point.y + inboxList.contentY)
                    const ids = []
                    for (let i = 0; i < inboxList.count; ++i) ids.push(window.cardIdAt(i))
                    const handle = window.cardHandles[draggingId]
                    if (!handle || target < 0) { window.dragTargetIndex = -1; return }
                    const from = ids.indexOf(draggingId)
                    if (handle.pinned) window.dragTargetIndex = Math.min(target, store.pinnedCardIds().length - 1)
                    else {
                        const targetHandle = window.cardHandles[ids[target]]
                        window.dragTargetIndex = targetHandle && targetHandle.reorderable && !targetHandle.pinned ? target : from
                    }
                }
                Timer {
                    interval: 40
                    repeat: true
                    running: reorderSurface.moved && reorderSurface.draggingId.length > 0
                    onTriggered: {
                        const delta = reorderSurface.pointerY < 48 ? -12 : reorderSurface.pointerY > reorderSurface.height - 48 ? 12 : 0
                        if (!delta) return
                        const before = inboxList.contentY
                        inboxList.contentY = Math.max(0, Math.min(inboxList.contentHeight - inboxList.height, before + delta))
                        window.dragOffset += inboxList.contentY - before
                        reorderSurface.updateTarget()
                    }
                }
                // Same column as the `=` handle inside the centred card frame.
                x: (parent.width - Math.min(parent.width - 32, 1200)) / 2
                y: 0
                width: window.tapTarget
                height: parent.height
                // A press on a handle keeps the pointer for the whole travel: the list
                // is a Flickable and would otherwise take the grab mid-drag, which
                // cancels the drag before the drop can be committed. Flicking is
                // unaffected elsewhere: a press that is not on a reorderable handle is
                // not accepted by this surface, so the list still gets it.
                preventStealing: true
                function startDragAt(mouse) {
                    const ids = Object.keys(window.cardHandles)
                    for (let i = 0; i < ids.length; ++i) {
                        const handle = window.cardHandles[ids[i]]
                        if (!handle || !handle.visible) continue
                        const p = handle.mapToItem(reorderSurface, 0, 0)
                        if (mouse.x >= p.x && mouse.x <= p.x + handle.width
                                && mouse.y >= p.y && mouse.y <= p.y + handle.height) {
                            if (!handle.reorderable) {
                                if (!handle.mail) window.dragFeedback = qsTr("This card is fixed to its scheduled time")
                                mouse.accepted = false
                                return
                            }
                            // Take the card id from the rendered handle: a recycled
                            // delegate keeps its original registry key, so the map
                            // entry can be stale.
                            const cardKey = String(handle.objectName).replace("reorderHandle-", "")
                            if (cardKey !== ids[i]) {
                                window.cardHandles[ids[i]] = undefined
                                window.cardHandles[cardKey] = handle
                            }
                            reorderSurface.draggingId = cardKey
                            reorderSurface.pressY = mouse.y
                            reorderSurface.pointerY = mouse.y
                            reorderSurface.moved = false
                            window.dragOffset = 0
                            window.dragFeedback = ""
                            window.dragTargetIndex = -1
                            mouse.accepted = true
                            return
                        }
                    }
                    mouse.accepted = false
                }
                onPressed: function (mouse) {
                    reorderSurface.startDragAt(mouse)
                    reorderSurface.touchPending = mouse.accepted && mouse.source !== Qt.MouseEventNotSynthesized
                    reorderSurface.touchLastY = mouse.y
                }
                onPressAndHold: function (mouse) {
                    if (reorderSurface.touchPending && reorderSurface.draggingId.length > 0) {
                        reorderSurface.touchPending = false
                        reorderSurface.pressY = mouse.y
                        reorderSurface.pointerY = mouse.y
                        window.dragCardId = reorderSurface.draggingId
                    }
                }
                // A press that lands on the same point as the previous release within
                // the double-click interval arrives as a double click, not as a press;
                // grabbing the handle twice in a row must still start a drag.
                onDoubleClicked: function (mouse) {
                    reorderSurface.startDragAt(mouse)
                }
                onPositionChanged: function (mouse) {
                    if (reorderSurface.draggingId.length === 0) {
                        mouse.accepted = false
                        return
                    }
                    if (touchPending) {
                        // Not held yet: pass the finger travel to the list as a scroll.
                        const maxY = Math.max(0, inboxList.contentHeight - inboxList.height)
                        inboxList.contentY = Math.max(0, Math.min(maxY, inboxList.contentY + touchLastY - mouse.y))
                        touchLastY = mouse.y
                        return
                    }
                    pointerY = mouse.y
                    if (!moved && Math.abs(mouse.y - pressY) < 8) return
                    moved = true
                    window.dragCardId = draggingId
                    window.dragOffset = mouse.y - pressY
                    updateTarget()
                }
                onReleased: function (mouse) {
                    if (reorderSurface.draggingId.length === 0) {
                        mouse.accepted = false
                        return
                    }
                    if (touchPending) {
                        touchPending = false
                        reorderSurface.draggingId = ""
                        window.dragCardId = ""
                        return
                    }
                    const cardId = reorderSurface.draggingId
                    pointerY = mouse.y
                    updateTarget()
                    const target = window.dragTargetIndex
                    const shouldCommit = moved
                    reorderSurface.draggingId = ""
                    window.dragCardId = ""
                    window.dragTargetIndex = -1
                    window.dragOffset = 0
                    moved = false
                    if (shouldCommit && target >= 0)
                        window.commitCardDrag(cardId, target)
                }
                // canceled() carries no event argument; a drag that was taken away is
                // never committed from here.
                onCanceled: function () {
                    touchPending = false
                    reorderSurface.draggingId = ""
                    window.dragCardId = ""
                    window.dragTargetIndex = -1
                    window.dragOffset = 0
                    moved = false
                }
            }
        }
    }
        Item {
            id: readerHost
            objectName: "desktopReaderHost"
            visible: window.desktopReader && stack.depth === 1
            SplitView.minimumWidth: 520
            SplitView.fillWidth: true
            clip: true
            Rectangle { anchors.fill: parent; color: window.surface; z: -1 }
            ColumnLayout {
                anchors.centerIn: parent
                width: Math.min(parent.width - 48, 400)
                visible: !window.readerOpen
                spacing: Kirigami.Units.largeSpacing
                Kirigami.Icon {
                    source: "mail-message"
                    color: window.mutedInk
                    Layout.preferredWidth: 48
                    Layout.preferredHeight: 48
                    Layout.alignment: Qt.AlignHCenter
                }
                Kirigami.Heading {
                    text: qsTr("Select a card to read")
                    color: window.ink
                    level: 2
                    font.family: window.themeFont.family
                    font.pointSize: window.themeFont.pointSize * 1.20
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }
                Label {
                    text: qsTr("Your inbox stays here while you read. Drag the divider to adjust the panes.")
                    color: window.mutedInk
                    wrapMode: Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                    Layout.fillWidth: true
                }
            }
        }
    }
    // Extra-button mouse events are not reliably delivered to TapHandler by
    // all Qt platform plugins, so use a MouseArea restricted to Back.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.BackButton
        onClicked: window.handleBack()
    }
    Dialog {
        id: deleteJournalDialog
        objectName: "deleteJournalDialog"
        property string cardId: ""
        title: qsTr("Delete private note?")
        modal: true
        width: Math.min(392, window.width - 32)
        anchors.centerIn: parent
        Material.theme: Material.Light
        Material.background: window.surface
        Material.foreground: window.ink
        background: Rectangle { color: window.surface; radius: 8; border.color: "#dce5e3" }
        contentItem: Label {
            text: qsTr("This permanently deletes the journal entry, not just its inbox card.")
            wrapMode: Text.Wrap
            color: window.ink
        }
        footer: DialogButtonBox {
            background: Rectangle { color: window.surface }
            Button {
                objectName: "deleteJournalCancel"
                text: qsTr("Cancel")
                implicitHeight: Math.max(48, window.tapTarget)
                Accessible.name: text
                onClicked: deleteJournalDialog.reject()
            }
            Button {
                objectName: "deleteJournalConfirm"
                text: qsTr("Delete")
                implicitHeight: Math.max(48, window.tapTarget)
                Accessible.name: text
                onClicked: {
                    if (store.enqueueOp(deleteJournalDialog.cardId, "delete_journal", {}))
                        deleteJournalDialog.accept()
                }
            }
        }
    }
    Dialog {
        id: noteDialog
        objectName: "noteDialog"
        property string saveError: ""
        Material.theme: Material.Light
        Material.background: window.surface
        Material.foreground: window.ink
        Material.accent: window.accent
        Material.primary: window.accent
        property string cardId
        title: qsTr("Card note")
        // Material's header title uses a fixed pixel size; follow the Android font scale.
        header: Label { text: noteDialog.title; visible: text.length > 0; elide: Label.ElideRight; padding: 24; bottomPadding: 0; font.pixelSize: Material.dialogTitleFontPixelSize * window.fontScaleFactor }
        modal: true
        width: Math.min(392, window.width - 32)
        implicitWidth: width
        background: Rectangle { color: window.surface; radius: 8; border.color: "#dce5e3" }
        anchors.centerIn: parent
        // Explicit English buttons: StandardButton labels follow the system
        // locale (be_BY shows Belarusian) while the app is English, and the
        // style paints them from the host color scheme. Explicit light
        // backgrounds keep them legible in every theme.
        footer: DialogButtonBox {
            background: Rectangle { color: window.surface }
            Button {
                id: noteSaveButton
                objectName: "noteSaveButton"
                text: qsTr("Save")
                implicitHeight: Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                palette.button: window.surface
                palette.buttonText: window.ink
                background: Rectangle {
                    radius: Kirigami.Units.cornerRadius
                    color: noteSaveButton.down ? "#e8eeed" : noteSaveButton.hovered ? "#eef3f2" : window.surface
                    border.width: noteSaveButton.visualFocus ? 2 : 1
                    border.color: noteSaveButton.visualFocus ? window.ink : "#dce5e3"
                }
                onClicked: {
                    if (store.saveNote(noteDialog.cardId, noteField.text)) {
                        noteDialog.saveError = ""
                        noteDialog.accept()
                    }
                    else noteDialog.saveError = qsTr("Couldn't save on this device · keep your draft open")
                }
            }
            Button {
                id: noteCancelButton
                objectName: "noteCancelButton"
                text: qsTr("Cancel")
                implicitHeight: Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                palette.button: window.surface
                palette.buttonText: window.ink
                background: Rectangle {
                    radius: Kirigami.Units.cornerRadius
                    color: noteCancelButton.down ? "#e8eeed" : noteCancelButton.hovered ? "#eef3f2" : window.surface
                    border.width: noteCancelButton.visualFocus ? 2 : 1
                    border.color: noteCancelButton.visualFocus ? window.ink : "#dce5e3"
                }
                onClicked: noteDialog.reject()
            }
        }
        onOpened: noteField.forceActiveFocus()
        // KDE Breeze TextArea assigns its TextArea target to a TextInput-only
        // mobile toolbar and aborts desktop root creation. Keep multiline edit
        // semantics using QtQuick.TextEdit inside a styled, scrollable frame.
        contentItem: Frame {
            implicitWidth: 0
            implicitHeight: 120
            padding: Kirigami.Units.smallSpacing
            background: Rectangle { color: window.surface; border.color: "#dce5e3"; radius: 4 }
            Flickable {
                id: noteScroll
                anchors.fill: parent
                clip: true
                contentWidth: width
                contentHeight: Math.max(height, noteField.contentHeight)
                boundsBehavior: Flickable.StopAtBounds
                TextEdit {
                    id: noteField
                    objectName: "noteField"
                    width: noteScroll.width
                    height: Math.max(noteScroll.height, contentHeight)
                    wrapMode: TextEdit.Wrap
                    selectByMouse: true
                    color: Kirigami.Theme.textColor
                    selectionColor: window.themeHighlight
                    selectedTextColor: Kirigami.Theme.highlightedTextColor
                    Accessible.role: Accessible.EditableText
                }
            }
        }
    }
    Dialog {
        id: createDialog
        objectName: "createDialog"
        property string saveError: ""
        readonly property bool journal: createKind.currentIndex === 1
        Material.theme: Material.Light
        Material.background: window.surface
        Material.foreground: window.ink
        Material.accent: window.accent
        Material.primary: window.accent
        title: qsTr("Create card")
        // Material's header title uses a fixed pixel size; follow the Android font scale.
        header: Label { text: createDialog.title; visible: text.length > 0; elide: Label.ElideRight; padding: 24; bottomPadding: 0; font.pixelSize: Material.dialogTitleFontPixelSize * window.fontScaleFactor }
        modal: true
        width: Math.min(392, window.width - 32)
        implicitWidth: width
        background: Rectangle { color: window.surface; radius: 8; border.color: "#dce5e3" }
        anchors.centerIn: parent
        // Explicit English buttons (see noteDialog): no locale-dependent
        // StandardButton labels, explicit light background in any style.
        footer: DialogButtonBox {
            background: Rectangle { color: window.surface }
            Button {
                id: createSaveButton
                objectName: "createSaveButton"
                text: qsTr("Create")
                enabled: (createDialog.journal ? createJournal.text : createTitle.text).trim().length > 0
                implicitHeight: Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                palette.button: window.surface
                palette.buttonText: window.ink
                background: Rectangle {
                    radius: Kirigami.Units.cornerRadius
                    color: createSaveButton.down ? "#e8eeed" : createSaveButton.hovered ? "#eef3f2" : window.surface
                    border.width: createSaveButton.visualFocus ? 2 : 1
                    border.color: createSaveButton.visualFocus ? window.ink : "#dce5e3"
                }
                onClicked: {
                    if (store.createCard(createDialog.journal ? createJournal.text : createTitle.text,
                                         createDialog.journal ? "" : createSummary.text,
                                         createDialog.journal ? "journal" : "manual")) {
                        createDialog.saveError = ""
                        createTitle.clear()
                        createSummary.clear()
                        createJournal.clear()
                        createDialog.accept()
                    }
                    else createDialog.saveError = qsTr("Couldn't save on this device · keep your draft open")
                }
            }
            Button {
                id: createCancelButton
                objectName: "createCancelButton"
                text: qsTr("Cancel")
                implicitHeight: Math.max(window.tapTarget, Kirigami.Units.gridUnit * 3)
                palette.button: window.surface
                palette.buttonText: window.ink
                background: Rectangle {
                    radius: Kirigami.Units.cornerRadius
                    color: createCancelButton.down ? "#e8eeed" : createCancelButton.hovered ? "#eef3f2" : window.surface
                    border.width: createCancelButton.visualFocus ? 2 : 1
                    border.color: createCancelButton.visualFocus ? window.ink : "#dce5e3"
                }
                onClicked: createDialog.reject()
            }
        }
        onOpened: (journal ? createJournal : createTitle).forceActiveFocus()
        contentItem: ColumnLayout {
            ComboBox {
                id: createKind
                objectName: "createKind"
                model: [qsTr("Task"), qsTr("Private journal note")]
                Layout.fillWidth: true
                Accessible.name: qsTr("Card kind")
                onActivated: (createDialog.journal ? createJournal : createTitle).forceActiveFocus()
            }
            TextField { id: createTitle; objectName: "createTitle"; visible: !createDialog.journal; placeholderText: qsTr("Title"); Layout.fillWidth: true }
            TextField { id: createSummary; objectName: "createSummary"; visible: !createDialog.journal; placeholderText: qsTr("Details (optional)"); Layout.fillWidth: true }
            ScrollView {
                visible: createDialog.journal
                Layout.fillWidth: true
                Layout.preferredHeight: 180
                TextArea {
                    id: createJournal
                    objectName: "createJournal"
                    placeholderText: qsTr("Write a private note…")
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                }
            }
            Label {
                visible: createDialog.journal
                text: qsTr("Private · saved offline and synced to your inbox. Your assistant can read it, not write it.")
                color: window.mutedInk
                wrapMode: Text.Wrap
                Layout.fillWidth: true
            }
        }
    }
    Dialog {
        id: updateDialog
        title: qsTr("Install Android update")
        // Material's header title uses a fixed pixel size; follow the Android font scale.
        header: Label { text: updateDialog.title; visible: text.length > 0; elide: Label.ElideRight; padding: 24; bottomPadding: 0; font.pixelSize: Material.dialogTitleFontPixelSize * window.fontScaleFactor }
        modal: true
        width: Math.min(392, window.width - 32)
        implicitWidth: width
        background: Rectangle { color: window.surface; radius: 8; border.color: "#dce5e3" }
        anchors.centerIn: parent
        contentItem: ColumnLayout {
            Label {
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: qsTr("Version %1 is downloaded and checksum-verified. Android will ask you to confirm installation.").arg(window.updateVersion)
            }
            RowLayout {
                Layout.alignment: Qt.AlignRight
                Button { text: qsTr("Later"); onClicked: updateDialog.close() }
                Button {
                    text: qsTr("Install")
                    onClicked: updater.installDownloadedUpdate()
                }
            }
        }
    }
}
