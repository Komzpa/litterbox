#include "androidupdater.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDir>
#include <QJsonDocument>
#include <QFile>
#include <QFileInfo>
#include <QJsonObject>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QtTest/QtTest>

namespace {
constexpr auto kPackageId = "org.qtproject.example.litterbox_qt";
constexpr auto kToken = "oracle-device-token";
const QByteArray kApkBytes("APK\0payload\xffv4", 14);

QByteArray manifest(const QString &version, const QString &package,
                    const QString &sha256, const QString &downloadPath)
{
    return QJsonDocument(QJsonObject{
        {QStringLiteral("version"), version},
        {QStringLiteral("package"), package},
        {QStringLiteral("sha256"), sha256},
        {QStringLiteral("download_path"), downloadPath}
    }).toJson(QJsonDocument::Compact);
}

class UpdateServer : public QObject
{
    Q_OBJECT
public:
    explicit UpdateServer(QObject *parent = nullptr)
        : QObject(parent)
    {
        connect(&m_server, &QTcpServer::newConnection, this, [this] {
            while (QTcpSocket *socket = m_server.nextPendingConnection()) {
                auto *buffer = new QByteArray;
                connect(socket, &QTcpSocket::readyRead, socket, [this, socket, buffer] {
                    buffer->append(socket->readAll());
                    const qsizetype headerEnd = buffer->indexOf("\r\n\r\n");
                    if (headerEnd < 0)
                        return;

                    const QByteArray headers = buffer->left(headerEnd);
                    const QByteArray requestLine = headers.split('\n').value(0).trimmed();
                    requests.append(headers);
                    const QByteArray path = requestLine.split(' ').value(1);
                    int status = 404;
                    QByteArray reason = "Not Found";
                    QByteArray body;
                    QByteArray contentType = "application/json";
                    if (path == "/v1/android/update") {
                        status = manifestStatus;
                        reason = status == 200 ? "OK" : "Service Unavailable";
                        body = manifestBody;
                    } else if (path == "/v1/android/update.apk") {
                        status = downloadStatus;
                        reason = status == 200 ? "OK" : "Service Unavailable";
                        contentType = "application/vnd.android.package-archive";
                        body = apkBody;
                    }
                    const QByteArray response = "HTTP/1.1 " + QByteArray::number(status) + " " + reason
                        + "\r\nContent-Type: " + contentType
                        + "\r\nContent-Length: " + QByteArray::number(body.size())
                        + "\r\nConnection: close\r\n\r\n" + body;
                    socket->write(response);
                    socket->disconnectFromHost();
                });
                connect(socket, &QTcpSocket::disconnected, socket, [socket, buffer] {
                    delete buffer;
                    socket->deleteLater();
                });
            }
        });
    }

    bool listen() { return m_server.listen(QHostAddress::LocalHost, 0); }
    QString baseUrl() const
    {
        return QStringLiteral("http://127.0.0.1:%1").arg(m_server.serverPort());
    }
    int requestCount(const QByteArray &path) const
    {
        int count = 0;
        for (const QByteArray &request : requests) {
            if (request.split('\n').value(0).contains(path))
                ++count;
        }
        return count;
    }

    QByteArray manifestBody;
    QByteArray apkBody = kApkBytes;
    int manifestStatus = 200;
    int downloadStatus = 200;
    QList<QByteArray> requests;

private:
    QTcpServer m_server;
};

void configure(AndroidUpdater &updater, const UpdateServer &server)
{
    updater.setBaseUrl(server.baseUrl());
    updater.setToken(QString::fromLatin1(kToken));
    updater.setPackageId(QString::fromLatin1(kPackageId));
    updater.setInstalledVersionCode(3);
}

bool requestsAreAuthenticated(const QList<QByteArray> &requests)
{
    if (requests.isEmpty())
        return false;
    for (const QByteArray &request : requests) {
        if (!request.contains("Authorization: Bearer " + QByteArray(kToken))
            || !request.contains("X-Litterbox-Api: 1"))
            return false;
    }
    return true;
}
} // namespace

QString downloadedPath(const QString &version)
{
    return QDir(QStandardPaths::writableLocation(QStandardPaths::AppDataLocation))
        .filePath(QStringLiteral("update-%1.apk").arg(version));
}

class AndroidUpdaterTest : public QObject
{
    Q_OBJECT
private slots:
    void initTestCase()
    {
        QCoreApplication::setOrganizationName(QStringLiteral("LitterboxUpdaterOracle"));
        QCoreApplication::setApplicationName(QStringLiteral("AndroidUpdater"));
        QStandardPaths::setTestModeEnabled(true);
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppDataLocation)).removeRecursively();
    }

    void cleanupTestCase()
    {
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppDataLocation)).removeRecursively();
    }

    void newerReleaseIsReadyOnlyAfterAuthenticatedFullDigest()
    {
        UpdateServer server;
        QVERIFY(server.listen());
        const QByteArray digest = QCryptographicHash::hash(kApkBytes, QCryptographicHash::Sha256).toHex();
        server.manifestBody = manifest(QStringLiteral("4"), QString::fromLatin1(kPackageId),
                                       QString::fromLatin1(digest), QStringLiteral("/v1/android/update.apk"));

        AndroidUpdater updater;
        configure(updater, server);
        QSignalSpy ready(&updater, &AndroidUpdater::updateReady);
        QSignalSpy noUpdate(&updater, &AndroidUpdater::noUpdateAvailable);
        QSignalSpy errors(&updater, &AndroidUpdater::errorOccurred);
        updater.checkForUpdates();

        QTRY_COMPARE(ready.size(), 1);
        QCOMPARE(noUpdate.size(), 0);
        QCOMPARE(errors.size(), 0);
        QCOMPARE(ready.constFirst().at(0).toString(), QStringLiteral("4"));
        QCOMPARE(ready.constFirst().at(1).toString(), QString::fromLatin1(digest));
        QCOMPARE(server.requests.size(), 2);
        QCOMPARE(server.requestCount("/v1/android/update "), 1);
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 1);
        QVERIFY(requestsAreAuthenticated(server.requests));
        QVERIFY(server.requests.at(0).startsWith("GET /v1/android/update HTTP/1.1"));
        QVERIFY(server.requests.at(1).startsWith("GET /v1/android/update.apk HTTP/1.1"));
        QFile downloaded(downloadedPath(QStringLiteral("4")));
        QVERIFY(downloaded.open(QIODevice::ReadOnly));
        QCOMPARE(downloaded.readAll(), kApkBytes);
        QVERIFY(!updater.busy());
    }

    void equalOrOlderReleaseDoesNotDownload_data()
    {
        QTest::addColumn<QString>("version");
        QTest::newRow("equal") << QStringLiteral("3");
        QTest::newRow("older") << QStringLiteral("2");
    }

    void equalOrOlderReleaseDoesNotDownload()
    {
        QFETCH(QString, version);
        UpdateServer server;
        QVERIFY(server.listen());
        const QByteArray digest = QCryptographicHash::hash(kApkBytes, QCryptographicHash::Sha256).toHex();
        server.manifestBody = manifest(version, QString::fromLatin1(kPackageId),
                                       QString::fromLatin1(digest), QStringLiteral("/v1/android/update.apk"));

        AndroidUpdater updater;
        configure(updater, server);
        QSignalSpy ready(&updater, &AndroidUpdater::updateReady);
        QSignalSpy noUpdate(&updater, &AndroidUpdater::noUpdateAvailable);
        updater.checkForUpdates();

        QTRY_COMPARE(noUpdate.size(), 1);
        QCOMPARE(ready.size(), 0);
        QCOMPARE(server.requestCount("/v1/android/update "), 1);
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 0);
        QVERIFY(requestsAreAuthenticated(server.requests));
        QVERIFY(!updater.busy());
    }

    void invalidPackageOrDownloadPathDoesNotFetchApk_data()
    {
        QTest::addColumn<QString>("package");
        QTest::addColumn<QString>("downloadPath");
        QTest::newRow("wrong-package") << QStringLiteral("org.qtproject.example")
                                        << QStringLiteral("/v1/android/update.apk");
        QTest::newRow("external-path") << QString::fromLatin1(kPackageId)
                                        << QStringLiteral("https://attacker.invalid/update.apk");
        QTest::newRow("absolute-path") << QString::fromLatin1(kPackageId)
                                        << QStringLiteral("/v1/android/other.apk");
    }

    void invalidPackageOrDownloadPathDoesNotFetchApk()
    {
        QFETCH(QString, package);
        QFETCH(QString, downloadPath);
        UpdateServer server;
        QVERIFY(server.listen());
        const QByteArray digest = QCryptographicHash::hash(kApkBytes, QCryptographicHash::Sha256).toHex();
        server.manifestBody = manifest(QStringLiteral("4"), package, QString::fromLatin1(digest), downloadPath);

        AndroidUpdater updater;
        configure(updater, server);
        QSignalSpy ready(&updater, &AndroidUpdater::updateReady);
        QSignalSpy errors(&updater, &AndroidUpdater::errorOccurred);
        updater.checkForUpdates();

        QTRY_COMPARE(errors.size(), 1);
        QCOMPARE(ready.size(), 0);
        QCOMPARE(server.requests.size(), 1);
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 0);
        QVERIFY(requestsAreAuthenticated(server.requests));
        QVERIFY(!updater.busy());
    }

    void checksumMismatchDoesNotMakeUpdateReady()
    {
        UpdateServer server;
        QVERIFY(server.listen());
        server.manifestBody = manifest(QStringLiteral("4"), QString::fromLatin1(kPackageId),
                                       QString(64, QLatin1Char('0')), QStringLiteral("/v1/android/update.apk"));

        AndroidUpdater updater;
        configure(updater, server);
        QSignalSpy ready(&updater, &AndroidUpdater::updateReady);
        QSignalSpy errors(&updater, &AndroidUpdater::errorOccurred);
        updater.checkForUpdates();

        QTRY_COMPARE(errors.size(), 1);
        QCOMPARE(ready.size(), 0);
        QVERIFY(errors.constFirst().at(0).toString().contains(QStringLiteral("checksum")));
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 1);
        QVERIFY(requestsAreAuthenticated(server.requests));
        QVERIFY(!QFileInfo::exists(downloadedPath(QStringLiteral("4"))));
        QVERIFY(!updater.busy());
    }

    void downloadFailureDoesNotMakeUpdateReady()
    {
        UpdateServer server;
        QVERIFY(server.listen());
        const QByteArray digest = QCryptographicHash::hash(kApkBytes, QCryptographicHash::Sha256).toHex();
        server.manifestBody = manifest(QStringLiteral("4"), QString::fromLatin1(kPackageId),
                                       QString::fromLatin1(digest), QStringLiteral("/v1/android/update.apk"));
        server.downloadStatus = 503;

        AndroidUpdater updater;
        configure(updater, server);
        QSignalSpy ready(&updater, &AndroidUpdater::updateReady);
        QSignalSpy errors(&updater, &AndroidUpdater::errorOccurred);
        updater.checkForUpdates();

        QTRY_COMPARE(errors.size(), 1);
        QCOMPARE(ready.size(), 0);
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 1);
        QVERIFY(requestsAreAuthenticated(server.requests));
        QVERIFY(!QFileInfo::exists(downloadedPath(QStringLiteral("4"))));
        QVERIFY(!updater.busy());
    }
    // R64: the start/resume/periodic trigger predownloads silently, the
    // verified APK is reused and never fetched twice for the same release.
    void automaticCheckPredownloadsOnceAndIsRateLimited()
    {
        UpdateServer server;
        QVERIFY(server.listen());
        const QByteArray digest = QCryptographicHash::hash(kApkBytes, QCryptographicHash::Sha256).toHex();
        server.manifestBody = manifest(QStringLiteral("5"), QString::fromLatin1(kPackageId),
                                       QString::fromLatin1(digest), QStringLiteral("/v1/android/update.apk"));
        QFile leftover(downloadedPath(QStringLiteral("2")));
        QVERIFY(leftover.open(QIODevice::WriteOnly));
        leftover.write("old");
        leftover.close();

        AndroidUpdater updater;
        configure(updater, server);
        updater.setClockForTesting(1000);
        QSignalSpy ready(&updater, &AndroidUpdater::updateReady);
        QSignalSpy noUpdate(&updater, &AndroidUpdater::noUpdateAvailable);
        QSignalSpy errors(&updater, &AndroidUpdater::errorOccurred);
        QVERIFY(updater.checkAutomatically());
        QVERIFY(updater.automatic());
        QTRY_COMPARE(ready.size(), 1);
        QCOMPARE(updater.readyVersion(), QStringLiteral("5"));
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 1);
        QVERIFY(QFileInfo::exists(downloadedPath(QStringLiteral("5"))));
        QVERIFY(!QFileInfo::exists(downloadedPath(QStringLiteral("2"))));
        QVERIFY(!updater.automatic());

        // Immediately again (e.g. a resume): rate limited, no request at all.
        QVERIFY(!updater.checkAutomatically());
        QCOMPARE(server.requests.size(), 2);

        // Hours later the same release is still served: reuse, no download.
        updater.setClockForTesting(1000 + AndroidUpdater::kAutoSuccessIntervalMs);
        QVERIFY(updater.checkAutomatically());
        QTRY_COMPARE(ready.size(), 2);
        QCOMPARE(server.requestCount("/v1/android/update "), 2);
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 1);
        // A manual check also reuses the verified file.
        updater.checkForUpdates();
        QTRY_COMPARE(ready.size(), 3);
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 1);
        QCOMPARE(noUpdate.size(), 0);
        QCOMPARE(errors.size(), 0);
        QFile::remove(downloadedPath(QStringLiteral("5")));
    }

    // R64/R55: no checks while offline; background failures stay off screen
    // and back off 15 min, 30 min, ... instead of retrying on every resume.
    void automaticCheckSkipsOfflineAndBacksOffSilently()
    {
        UpdateServer server;
        QVERIFY(server.listen());
        server.manifestStatus = 500;
        server.manifestBody = "{}";

        AndroidUpdater updater;
        configure(updater, server);
        updater.setClockForTesting(0);
        QSignalSpy failed(&updater, &AndroidUpdater::automaticCheckFailed);
        QSignalSpy errors(&updater, &AndroidUpdater::errorOccurred);
        QSignalSpy noUpdate(&updater, &AndroidUpdater::noUpdateAvailable);

        updater.setOnline(false);
        QVERIFY(!updater.checkAutomatically());
        QCOMPARE(server.requests.size(), 0);

        updater.setOnline(true);
        QVERIFY(updater.checkAutomatically());
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(errors.size(), 0);
        QCOMPARE(updater.nextAutomaticCheckMs(), AndroidUpdater::kAutoFailureBaseMs);
        QVERIFY(!updater.checkAutomatically());
        QCOMPARE(server.requests.size(), 1);

        updater.setClockForTesting(AndroidUpdater::kAutoFailureBaseMs);
        QVERIFY(updater.checkAutomatically());
        QTRY_COMPARE(failed.size(), 2);
        QCOMPARE(updater.nextAutomaticCheckMs(), 3 * AndroidUpdater::kAutoFailureBaseMs);

        // Recovery: the next due check succeeds silently (no toast) and the
        // schedule returns to the normal interval.
        server.manifestStatus = 200;
        server.manifestBody = manifest(QStringLiteral("3"), QString::fromLatin1(kPackageId),
                                       QString(64, QLatin1Char('a')), QStringLiteral("/v1/android/update.apk"));
        updater.setClockForTesting(3 * AndroidUpdater::kAutoFailureBaseMs);
        QVERIFY(updater.checkAutomatically());
        QTRY_VERIFY(!updater.busy());
        QCOMPARE(noUpdate.size(), 0);
        QCOMPARE(errors.size(), 0);
        QCOMPARE(updater.nextAutomaticCheckMs(),
                 3 * AndroidUpdater::kAutoFailureBaseMs + AndroidUpdater::kAutoSuccessIntervalMs);
        QCOMPARE(server.requestCount("/v1/android/update.apk "), 0);
    }

    // R64: an automatic predownload with a wrong digest is never offered.
    void automaticChecksumMismatchIsNotOffered()
    {
        UpdateServer server;
        QVERIFY(server.listen());
        server.manifestBody = manifest(QStringLiteral("6"), QString::fromLatin1(kPackageId),
                                       QString(64, QLatin1Char('0')), QStringLiteral("/v1/android/update.apk"));
        AndroidUpdater updater;
        configure(updater, server);
        updater.setClockForTesting(0);
        QSignalSpy ready(&updater, &AndroidUpdater::updateReady);
        QSignalSpy failed(&updater, &AndroidUpdater::automaticCheckFailed);
        QVERIFY(updater.checkAutomatically());
        QTRY_COMPARE(failed.size(), 1);
        QCOMPARE(ready.size(), 0);
        QVERIFY(updater.readyVersion().isEmpty());
        QVERIFY(!QFileInfo::exists(downloadedPath(QStringLiteral("6"))));
    }

    void resumableDownloadRecoversAcrossInterruptionAndReusesVerifiedApk()
    {
        QTcpServer server;
        QVERIFY(server.listen(QHostAddress::LocalHost, 0));
        const QByteArray fullApk = QByteArray("APKHEADER-0123456789-").repeated(128);
        const QByteArray digest = QCryptographicHash::hash(fullApk, QCryptographicHash::Sha256).toHex();
        const QByteArray manifestJson = manifest(QStringLiteral("7"), QString::fromLatin1(kPackageId),
                                                 QString::fromLatin1(digest), QStringLiteral("/v1/android/update.apk"));
        int apkAttempts = 0;
        QList<QByteArray> seenRanges;
        connect(&server, &QTcpServer::newConnection, &server, [&] {
            while (QTcpSocket *socket = server.nextPendingConnection()) {
                auto *buf = new QByteArray;
                connect(socket, &QTcpSocket::readyRead, socket, [&, socket, buf] {
                    buf->append(socket->readAll());
                    const qsizetype end = buf->indexOf("\r\n\r\n");
                    if (end < 0) return;
                    const QByteArray req = buf->left(end);
                    const QByteArray first = req.split('\n').value(0);
                    if (first.contains("/v1/android/update ")) {
                        socket->write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
                            + QByteArray::number(manifestJson.size()) + "\r\nConnection: close\r\n\r\n" + manifestJson);
                        socket->disconnectFromHost();
                        return;
                    }
                    ++apkAttempts;
                    const qsizetype rangePos = req.indexOf("Range: bytes=");
                    if (apkAttempts == 1 && rangePos < 0) {
                        // Cut TCP mid-transfer after sending half the body.
                        const qsizetype half = fullApk.size() / 2;
                        socket->write("HTTP/1.1 200 OK\r\nContent-Type: application/vnd.android.package-archive\r\nContent-Length: "
                            + QByteArray::number(fullApk.size()) + "\r\nConnection: close\r\n\r\n" + fullApk.left(half));
                        socket->flush();
                        socket->abort();
                        return;
                    }
                    qint64 offset = 0;
                    if (rangePos >= 0) {
                        const qsizetype lineEnd = req.indexOf('\r', rangePos);
                        const QByteArray rangeHeader = req.mid(rangePos, lineEnd - rangePos);
                        seenRanges.append(rangeHeader);
                        const QByteArray numPart = req.mid(rangePos + 13, req.indexOf('-', rangePos + 13) - (rangePos + 13));
                        offset = numPart.toLongLong();
                    }
                    const QByteArray tail = fullApk.mid(offset);
                    socket->write("HTTP/1.1 206 Partial Content\r\nContent-Type: application/vnd.android.package-archive\r\nContent-Range: bytes "
                        + QByteArray::number(offset) + "-" + QByteArray::number(fullApk.size() - 1) + "/"
                        + QByteArray::number(fullApk.size()) + "\r\nContent-Length: " + QByteArray::number(tail.size())
                        + "\r\nConnection: close\r\n\r\n" + tail);
                    socket->disconnectFromHost();
                });
                connect(socket, &QTcpSocket::disconnected, socket, [socket, buf] {
                    delete buf;
                    socket->deleteLater();
                });
            }
        });

        const QString baseUrl = QStringLiteral("http://127.0.0.1:%1").arg(server.serverPort());
        QFile::remove(downloadedPath(QStringLiteral("7")));
        {
            AndroidUpdater firstRun;
            firstRun.setBaseUrl(baseUrl);
            firstRun.setToken(QString::fromLatin1(kToken));
            firstRun.setPackageId(QString::fromLatin1(kPackageId));
            firstRun.setInstalledVersionCode(3);
            QSignalSpy errors(&firstRun, &AndroidUpdater::errorOccurred);
            QSignalSpy ready(&firstRun, &AndroidUpdater::updateReady);
            QSignalSpy progress(&firstRun, &AndroidUpdater::progressChanged);

            // First attempt fails halfway through; partial bytes must stay on disk.
            firstRun.checkForUpdates();
            QTRY_COMPARE(errors.size(), 1);
            QCOMPARE(ready.size(), 0);
            QVERIFY(!progress.isEmpty());

            // Second attempt must send Range and complete via 206.
            firstRun.checkForUpdates();
            QTRY_COMPARE(ready.size(), 1);
            QCOMPARE(ready.constFirst().at(0).toString(), QStringLiteral("7"));
            QCOMPARE(ready.constFirst().at(1).toString(), QString::fromLatin1(digest));
            QCOMPARE(seenRanges.size(), 1);
            QVERIFY(seenRanges.constFirst().startsWith("Range: bytes=" + QByteArray::number(fullApk.size() / 2) + "-"));
            QCOMPARE(firstRun.downloadPercent(), -1);
            QFile finalFile(downloadedPath(QStringLiteral("7")));
            QVERIFY(finalFile.open(QIODevice::ReadOnly));
            QCOMPARE(finalFile.readAll(), fullApk);
        }

        // Fresh updater instance (simulating app restart) must reuse the verified file without re-downloading.
        const int beforeRestartAttempts = apkAttempts;
        AndroidUpdater restarted;
        restarted.setBaseUrl(baseUrl);
        restarted.setToken(QString::fromLatin1(kToken));
        restarted.setPackageId(QString::fromLatin1(kPackageId));
        restarted.setInstalledVersionCode(3);
        QSignalSpy readyAgain(&restarted, &AndroidUpdater::updateReady);
        restarted.checkForUpdates();
        QTRY_COMPARE(readyAgain.size(), 1);
        QCOMPARE(apkAttempts, beforeRestartAttempts);
        QFile::remove(downloadedPath(QStringLiteral("7")));
    }

    void serverBuildChangeBypassesCooldownAndChecksImmediately()
    {
        UpdateServer server;
        QVERIFY(server.listen());
        server.manifestBody = manifest(QStringLiteral("3"), QString::fromLatin1(kPackageId),
                                       QString(64, QLatin1Char('a')), QStringLiteral("/v1/android/update.apk"));

        AndroidUpdater updater;
        configure(updater, server);
        updater.setClockForTesting(1000);
        updater.notifyServerBuildChanged(QStringLiteral("build-1"));
        QCOMPARE(server.requests.size(), 0); // Initial build header does not double-trigger startup check.

        QVERIFY(updater.checkAutomatically());
        QTRY_VERIFY(!updater.busy());
        QCOMPARE(server.requestCount("/v1/android/update "), 1);
        QVERIFY(!updater.checkAutomatically()); // Inside 6h cooldown.

        updater.notifyServerBuildChanged(QStringLiteral("build-2"));
        QTRY_VERIFY(!updater.busy());
        QCOMPARE(server.requestCount("/v1/android/update "), 2);
    }
};

QTEST_GUILESS_MAIN(AndroidUpdaterTest)
#include "tst_androidupdater.moc"
