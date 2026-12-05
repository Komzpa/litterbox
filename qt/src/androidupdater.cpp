#include "androidupdater.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QUrl>

#ifdef Q_OS_ANDROID
#include <QJniObject>
#include <QtCore/qcoreapplication_platform.h>
#endif

namespace {
constexpr auto kManifestPath = "/v1/android/update";
constexpr auto kDownloadPath = "/v1/android/update.apk";
constexpr auto kClientApiHeader = "X-Litterbox-Api";
constexpr qint64 kMaxManifestBytes = 64 * 1024;
constexpr qint64 kMaxApkBytes = 256LL * 1024 * 1024;

QString normalizeUrl(const QString &baseUrl)
{
    QString url = baseUrl;
    while (url.endsWith(QLatin1Char('/')))
        url.chop(1);
    return url;
}

bool validSha256(const QString &value)
{
    static const QRegularExpression pattern(QStringLiteral("\\A[0-9a-fA-F]{64}\\z"));
    return pattern.match(value).hasMatch();
}

QString sha256File(const QString &path, qint64 *sizeOut = nullptr)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    QCryptographicHash hasher(QCryptographicHash::Sha256);
    if (!hasher.addData(&file))
        return {};
    if (sizeOut)
        *sizeOut = file.size();
    return QString::fromLatin1(hasher.result().toHex());
}
} // namespace

AndroidUpdater::AndroidUpdater(QObject *parent)
    : QObject(parent)
    , m_nam(new QNetworkAccessManager(this))
{
    connect(&m_autoTimer, &QTimer::timeout, this, [this] { checkAutomatically(); });
}

void AndroidUpdater::setOnline(bool online)
{
    if (m_online == online)
        return;
    m_online = online;
    emit onlineChanged();
}

void AndroidUpdater::setAutoCheckPeriod(int milliseconds)
{
    m_autoTimer.stop();
    if (milliseconds > 0) {
        m_autoTimer.setInterval(milliseconds);
        m_autoTimer.start();
    }
}

qint64 AndroidUpdater::nowMs() const
{
    return m_clockOverrideMs >= 0 ? m_clockOverrideMs : QDateTime::currentMSecsSinceEpoch();
}

void AndroidUpdater::scheduleAfter(bool success)
{
    if (success) {
        m_autoFailures = 0;
        m_nextAutoCheckMs = nowMs() + kAutoSuccessIntervalMs;
        return;
    }
    ++m_autoFailures;
    qint64 delay = kAutoFailureBaseMs;
    for (int i = 1; i < m_autoFailures && delay < kAutoSuccessIntervalMs; ++i)
        delay *= 2;
    m_nextAutoCheckMs = nowMs() + qMin(delay, kAutoSuccessIntervalMs);
}

bool AndroidUpdater::checkAutomatically()
{
    if (m_busy || !m_online || m_baseUrl.isEmpty() || m_packageId.isEmpty() || m_token.isEmpty()
        || m_installedVersionCode <= 0 || nowMs() < m_nextAutoCheckMs)
        return false;
    return startCheck(true);
}

void AndroidUpdater::notifyServerBuildChanged(const QString &build)
{
    const QString trimmed = build.trimmed();
    if (trimmed.isEmpty() || trimmed == m_lastServerBuild)
        return;
    const bool initial = m_lastServerBuild.isEmpty();
    m_lastServerBuild = trimmed;
    if (initial)
        return;
    m_nextAutoCheckMs = 0;
    m_autoFailures = 0;
    checkAutomatically();
}

AndroidUpdater::~AndroidUpdater()
{
    if (m_manifestReply) {
        disconnect(m_manifestReply, nullptr, this, nullptr);
        m_manifestReply->abort();
    }
    if (m_downloadReply) {
        disconnect(m_downloadReply, nullptr, this, nullptr);
        m_downloadReply->abort();
    }
    if (m_partFile) {
        m_partFile->flush();
        m_partFile->close();
        delete m_partFile;
    }
}

QString AndroidUpdater::baseUrl() const { return m_baseUrl; }
void AndroidUpdater::setBaseUrl(const QString &url)
{
    const QString normalized = normalizeUrl(url);
    if (m_baseUrl == normalized)
        return;
    m_baseUrl = normalized;
    emit baseUrlChanged();
    // Switch an active download seamlessly to the new route via HTTP Range.
    if (m_downloadReply && !m_pendingRelativePath.isEmpty()) {
        disconnect(m_downloadReply, nullptr, this, nullptr);
        m_downloadReply->abort();
        m_downloadReply->deleteLater();
        m_downloadReply = nullptr;
        discardDownload(false);
        startDownload(m_pendingRelativePath);
    }
}

QString AndroidUpdater::token() const { return m_token; }
void AndroidUpdater::setToken(const QString &token)
{
    if (m_token == token)
        return;
    m_token = token;
    emit tokenChanged();
}

QString AndroidUpdater::packageId() const { return m_packageId; }
void AndroidUpdater::setPackageId(const QString &packageId)
{
    if (m_packageId == packageId)
        return;
    m_packageId = packageId;
    emit packageIdChanged();
}

int AndroidUpdater::installedVersionCode() const { return m_installedVersionCode; }
void AndroidUpdater::setInstalledVersionCode(int versionCode)
{
    if (m_installedVersionCode == versionCode)
        return;
    m_installedVersionCode = versionCode;
    emit installedVersionCodeChanged();
}

bool AndroidUpdater::busy() const { return m_busy; }
bool AndroidUpdater::supported() const
{
#ifdef Q_OS_ANDROID
    return true;
#else
    return false;
#endif
}

bool AndroidUpdater::readInstalledVersionCode()
{
#ifdef Q_OS_ANDROID
    const QJniObject context = QNativeInterface::QAndroidApplication::context();
    if (!context.isValid())
        return false;
    const QJniObject packageManager = context.callObjectMethod(
        "getPackageManager", "()Landroid/content/pm/PackageManager;");
    if (!packageManager.isValid())
        return false;
    const QJniObject packageName = context.callObjectMethod(
        "getPackageName", "()Ljava/lang/String;");
    if (!packageName.isValid())
        return false;
    const QJniObject packageInfo = packageManager.callObjectMethod(
        "getPackageInfo", "(Ljava/lang/String;I)Landroid/content/pm/PackageInfo;",
        packageName.object(), jint(0));
    if (!packageInfo.isValid())
        return false;
    const int versionCode = packageInfo.getField<jint>("versionCode");
    if (versionCode <= 0)
        return false;
    setInstalledVersionCode(versionCode);
    return true;
#else
    return false;
#endif
}

QNetworkRequest AndroidUpdater::buildRequest(const QString &path, const QByteArray &accept) const
{
    QNetworkRequest request(QUrl(m_baseUrl + path));
    request.setRawHeader("Accept", accept);
    request.setRawHeader(kClientApiHeader, "1");
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    if (!m_token.isEmpty())
        request.setRawHeader("Authorization", "Bearer " + m_token.toUtf8());
    return request;
}

void AndroidUpdater::setBusy(bool value)
{
    if (m_busy == value)
        return;
    m_busy = value;
    emit busyChanged();
}

void AndroidUpdater::checkForUpdates()
{
    startCheck(false);
}

bool AndroidUpdater::startCheck(bool automatic)
{
    if (m_busy)
        return false;
    m_automaticRun = automatic;
    if (m_baseUrl.isEmpty() || m_packageId.isEmpty() || m_token.isEmpty()) {
        finishWithError(tr("update server, package, and device token are required"));
        return false;
    }
    const QUrl origin(m_baseUrl);
    if (!origin.isValid() || (origin.scheme() != QStringLiteral("https")
                              && origin.scheme() != QStringLiteral("http"))
        || origin.host().isEmpty() || !origin.userInfo().isEmpty() || !origin.query().isEmpty()
        || !origin.fragment().isEmpty()) {
        finishWithError(tr("update server URL is invalid"));
        return false;
    }
    if (m_installedVersionCode <= 0) {
        finishWithError(tr("installed Android version is unavailable"));
        return false;
    }

    // A verified APK from an earlier check stays until the manifest names a
    // different release (R64: never download the same version twice).
    m_apkPath.clear();
    m_pendingVersion.clear();
    m_pendingSha256.clear();
    m_manifestBody.clear();
    m_manifestTooLarge = false;
    setBusy(true);
    m_manifestReply = m_nam->get(buildRequest(QLatin1String(kManifestPath), "application/json"));
    connect(m_manifestReply, &QNetworkReply::readyRead, this, &AndroidUpdater::onManifestReadyRead);
    connect(m_manifestReply, &QNetworkReply::finished, this, &AndroidUpdater::onManifestFinished);
    return true;
}

void AndroidUpdater::finishNoUpdate()
{
    const bool automatic = m_automaticRun;
    scheduleAfter(true);
    setBusy(false);
    m_automaticRun = false;
    if (!automatic)
        emit noUpdateAvailable();
}

void AndroidUpdater::finishReady()
{
    scheduleAfter(true);
    setBusy(false);
    m_automaticRun = false;
    emit updateReady(m_readyVersion, m_readySha256);
}

void AndroidUpdater::discardReady()
{
    if (!m_readyApkPath.isEmpty())
        QFile::remove(m_readyApkPath);
    m_readyApkPath.clear();
    m_readySha256.clear();
    if (!m_readyVersion.isEmpty()) {
        m_readyVersion.clear();
        emit readyVersionChanged();
    }
}

void AndroidUpdater::onManifestReadyRead()
{
    if (!m_manifestReply)
        return;
    const QByteArray chunk = m_manifestReply->readAll();
    if (m_manifestBody.size() + chunk.size() > kMaxManifestBytes) {
        m_manifestTooLarge = true;
        m_manifestReply->abort();
        return;
    }
    m_manifestBody.append(chunk);
}

void AndroidUpdater::onManifestFinished()
{
    if (!m_manifestReply)
        return;
    const int status = m_manifestReply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const bool transportError = m_manifestReply->error() != QNetworkReply::NoError;
    const QByteArray lastBytes = m_manifestReply->readAll();
    if (m_manifestBody.size() + lastBytes.size() > kMaxManifestBytes)
        m_manifestTooLarge = true;
    else
        m_manifestBody.append(lastBytes);
    m_manifestReply->deleteLater();
    m_manifestReply = nullptr;

    if (m_manifestTooLarge) {
        finishWithError(tr("update manifest exceeds size limit"));
        return;
    }
    if (transportError || status != 200) {
        if (transportError && status == 0 && m_manifestReply == nullptr) {
            // already cleared
        }
        if (status == 0 && transportError)
            emit transportFailed();
        if (!transportError && status == 503) {
            finishNoUpdate();
            return;
        }
        finishWithError(tr("update manifest unavailable (HTTP %1)").arg(status));
        return;
    }

    QJsonParseError parseError{};
    const QJsonDocument document = QJsonDocument::fromJson(m_manifestBody, &parseError);
    if (parseError.error != QJsonParseError::NoError || !document.isObject()) {
        finishWithError(tr("update manifest is not valid JSON"));
        return;
    }
    const QJsonObject manifest = document.object();
    const QString version = manifest.value(QStringLiteral("version")).toString();
    const QString package = manifest.value(QStringLiteral("package")).toString();
    const QString sha256 = manifest.value(QStringLiteral("sha256")).toString();
    const QString downloadPath = manifest.value(QStringLiteral("download_path")).toString();

    if (version.isEmpty() || package.isEmpty() || sha256.isEmpty() || downloadPath.isEmpty()) {
        finishWithError(tr("update manifest is missing required fields"));
        return;
    }
    if (package != m_packageId) {
        finishWithError(tr("update package identity does not match this app"));
        return;
    }
    if (!validSha256(sha256)) {
        finishWithError(tr("update manifest SHA-256 is invalid"));
        return;
    }
    if (downloadPath != QLatin1String(kDownloadPath)) {
        finishWithError(tr("update download path is not the fixed same-origin route"));
        return;
    }

    bool validCode = false;
    const int remoteCode = version.toInt(&validCode);
    if (!validCode || remoteCode <= 0) {
        finishWithError(tr("update version is not a valid versionCode"));
        return;
    }
    if (remoteCode <= m_installedVersionCode) {
        discardReady();
        finishNoUpdate();
        return;
    }

    if (version == m_readyVersion && sha256.toLower() == m_readySha256
        && QFileInfo::exists(m_readyApkPath)) {
        finishReady();
        return;
    }
    const QString expectedSha = sha256.toLower();
    const QString dataDir = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    if (!dataDir.isEmpty()) {
        const QString existingApk = dataDir + QStringLiteral("/update-%1.apk").arg(version);
        if (QFileInfo::exists(existingApk)) {
            qint64 existingSize = 0;
            if (sha256File(existingApk, &existingSize) == expectedSha && existingSize > 0 && existingSize <= kMaxApkBytes) {
                m_readyApkPath = existingApk;
                m_readySha256 = expectedSha;
                m_readyVersion = version;
                emit readyVersionChanged();
                finishReady();
                return;
            }
            QFile::remove(existingApk);
        }
    }
    discardReady();
    m_pendingVersion = version;
    m_pendingSha256 = expectedSha;
    m_pendingRelativePath = downloadPath;
    startDownload(downloadPath);
}

void AndroidUpdater::updateProgress(qint64 downloaded, qint64 total)
{
    int percent = total > 0 ? int(qBound(qint64(0), (downloaded * 100) / total, qint64(100))) : 0;
    if (m_downloadedBytes == downloaded && m_totalBytes == total && m_downloadPercent == percent)
        return;
    const bool changed = m_downloadPercent != percent || m_totalBytes != total
        || (m_totalBytes <= 0 && m_downloadedBytes != downloaded);
    m_downloadedBytes = downloaded;
    m_totalBytes = total;
    m_downloadPercent = percent;
    if (changed)
        emit progressChanged();
}

void AndroidUpdater::resetProgress()
{
    if (m_downloadedBytes == 0 && m_totalBytes == 0 && m_downloadPercent == -1)
        return;
    m_downloadedBytes = 0;
    m_totalBytes = 0;
    m_downloadPercent = -1;
    emit progressChanged();
}

void AndroidUpdater::startDownload(const QString &relativePath)
{
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    if (dir.isEmpty() || !QDir().mkpath(dir)) {
        finishWithError(tr("could not create download directory"));
        return;
    }
    m_apkPath = dir + QStringLiteral("/update-%1.apk").arg(m_pendingVersion);
    m_partPath = dir + QStringLiteral("/update-%1-%2.apk.part").arg(m_pendingVersion, m_pendingSha256.left(16));
    // Keep at most one pending APK and one partial download: drop leftovers of other releases.
    const QStringList stale = QDir(dir).entryList({QStringLiteral("update-*.apk"), QStringLiteral("update-*.apk.part")}, QDir::Files);
    for (const QString &name : stale) {
        const QString path = dir + QLatin1Char('/') + name;
        if (path != m_apkPath && path != m_partPath)
            QFile::remove(path);
    }
    QFileInfo partInfo(m_partPath);
    m_resumeOffset = partInfo.exists() ? partInfo.size() : 0;
    if (m_resumeOffset > kMaxApkBytes) {
        QFile::remove(m_partPath);
        m_resumeOffset = 0;
    }
    m_filePrepared = false;
    m_downloadedBytes = m_resumeOffset;
    m_totalBytes = 0;
    m_downloadPercent = -1;
    m_downloadError.clear();
    QNetworkRequest req = buildRequest(relativePath, "application/vnd.android.package-archive");
    if (m_resumeOffset > 0) {
        req.setRawHeader("Range", "bytes=" + QByteArray::number(m_resumeOffset) + "-");
        req.setRawHeader("If-Range", "\"" + m_pendingSha256.toLatin1() + "\"");
    }
    m_downloadReply = m_nam->get(req);
    connect(m_downloadReply, &QNetworkReply::readyRead, this, &AndroidUpdater::onDownloadReadyRead);
    connect(m_downloadReply, &QNetworkReply::finished, this, &AndroidUpdater::onDownloadFinished);
}

bool AndroidUpdater::prepareDownloadFile()
{
    if (m_filePrepared)
        return true;
    if (!m_downloadReply)
        return false;
    const int status = m_downloadReply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const qint64 contentLength = m_downloadReply->header(QNetworkRequest::ContentLengthHeader).toLongLong();
    if (status == 206 && m_resumeOffset > 0) {
        const QString contentRange = QString::fromLatin1(m_downloadReply->rawHeader("Content-Range")).trimmed();
        static const QRegularExpression rangeRe(QStringLiteral("\\Abytes (\\d+)-(\\d+)/(\\d+|\\*)\\z"));
        const QRegularExpressionMatch m = rangeRe.match(contentRange);
        if (!m.hasMatch() || m.captured(1).toLongLong() != m_resumeOffset) {
            m_downloadError = tr("invalid partial update response");
            m_downloadReply->abort();
            return false;
        }
        qint64 total = 0;
        if (m.captured(3) != QStringLiteral("*"))
            total = m.captured(3).toLongLong();
        else if (contentLength > 0)
            total = m_resumeOffset + contentLength;
        m_partFile = new QFile(m_partPath);
        if (!m_partFile->open(QIODevice::WriteOnly | QIODevice::Append)) {
            delete m_partFile;
            m_partFile = nullptr;
            m_downloadError = tr("could not write update file");
            m_downloadReply->abort();
            return false;
        }
        m_filePrepared = true;
        updateProgress(m_resumeOffset, total);
        return true;
    }
    if (status == 200) {
        m_partFile = new QFile(m_partPath);
        if (!m_partFile->open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            delete m_partFile;
            m_partFile = nullptr;
            m_downloadError = tr("could not write update file");
            m_downloadReply->abort();
            return false;
        }
        m_filePrepared = true;
        updateProgress(0, contentLength > 0 ? contentLength : 0);
        return true;
    }
    return false;
}

void AndroidUpdater::onDownloadReadyRead()
{
    if (!m_downloadReply || !m_downloadError.isEmpty())
        return;
    if (!prepareDownloadFile())
        return;
    const QByteArray chunk = m_downloadReply->readAll();
    if (chunk.isEmpty())
        return;
    if (m_downloadedBytes + chunk.size() > kMaxApkBytes) {
        m_downloadError = tr("update APK exceeds size limit");
        m_downloadReply->abort();
        return;
    }
    const qint64 written = m_partFile->write(chunk);
    if (written != chunk.size()) {
        m_downloadError = tr("could not write complete update APK");
        m_downloadReply->abort();
        return;
    }
    updateProgress(m_downloadedBytes + written, m_totalBytes);
}

void AndroidUpdater::onDownloadFinished()
{
    if (!m_downloadReply)
        return;
    const int status = m_downloadReply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
    const bool transportError = m_downloadReply->error() != QNetworkReply::NoError;
    const QByteArray remainder = m_downloadReply->readAll();
    if (m_downloadError.isEmpty() && (status == 200 || status == 206) && !remainder.isEmpty()) {
        if (prepareDownloadFile()) {
            if (m_downloadedBytes + remainder.size() > kMaxApkBytes) {
                m_downloadError = tr("update APK exceeds size limit");
            } else if (m_partFile->write(remainder) != remainder.size()) {
                m_downloadError = tr("could not write complete update APK");
            } else {
                updateProgress(m_downloadedBytes + remainder.size(), m_totalBytes);
            }
        }
    }
    m_downloadReply->deleteLater();
    m_downloadReply = nullptr;

    if (m_partFile) {
        m_partFile->flush();
        m_partFile->close();
        delete m_partFile;
        m_partFile = nullptr;
    }

    const QString downloadError = m_downloadError;
    if (!downloadError.isEmpty()) {
        discardDownload(true);
        resetProgress();
        finishWithError(downloadError);
        return;
    }

    if (status == 416 && !transportError && m_resumeOffset > 0) {
        qint64 existingSize = 0;
        if (sha256File(m_partPath, &existingSize) == m_pendingSha256 && existingSize > 0 && existingSize <= kMaxApkBytes) {
            QFile::remove(m_apkPath);
            if (QFile::rename(m_partPath, m_apkPath)) {
                m_readyApkPath = m_apkPath;
                m_readySha256 = m_pendingSha256;
                m_readyVersion = m_pendingVersion;
                m_apkPath.clear();
                m_partPath.clear();
                m_pendingRelativePath.clear();
                resetProgress();
                emit readyVersionChanged();
                finishReady();
                return;
            }
        }
        discardDownload(true);
        resetProgress();
        finishWithError(tr("update download failed (HTTP %1)").arg(status));
        return;
    }

    if (transportError || (status != 200 && status != 206) || m_downloadedBytes == 0) {
        if (transportError && status == 0)
            emit transportFailed();
        // Keep partial file on transient interruption so the next attempt resumes via Range.
        const bool discardPart = (status == 404 || status == 410);
        discardDownload(discardPart);
        resetProgress();
        finishWithError(tr("update download failed (HTTP %1)").arg(status));
        return;
    }

    qint64 finalSize = 0;
    const QString actualSha = sha256File(m_partPath, &finalSize);
    if (actualSha != m_pendingSha256 || finalSize <= 0 || finalSize > kMaxApkBytes) {
        discardDownload(true);
        resetProgress();
        finishWithError(tr("update checksum verification failed"));
        return;
    }

    QFile::remove(m_apkPath);
    if (!QFile::rename(m_partPath, m_apkPath)) {
        discardDownload(true);
        resetProgress();
        finishWithError(tr("could not finalize update file"));
        return;
    }
    m_readyApkPath = m_apkPath;
    m_readySha256 = m_pendingSha256;
    m_readyVersion = m_pendingVersion;
    m_apkPath.clear();
    m_partPath.clear();
    m_pendingRelativePath.clear();
    resetProgress();
    emit readyVersionChanged();
    finishReady();
}

void AndroidUpdater::discardDownload(bool deletePart)
{
    if (m_partFile) {
        m_partFile->flush();
        m_partFile->close();
        delete m_partFile;
        m_partFile = nullptr;
    }
    if (deletePart && !m_partPath.isEmpty())
        QFile::remove(m_partPath);
    if (deletePart)
        m_partPath.clear();
    m_apkPath.clear();
}

void AndroidUpdater::installDownloadedUpdate()
{
    if (m_readyApkPath.isEmpty()) {
        emit errorOccurred(tr("no verified update is ready to install"));
        return;
    }
#ifdef Q_OS_ANDROID
    const QJniObject context = QNativeInterface::QAndroidApplication::context();
    if (!context.isValid()) {
        emit errorOccurred(tr("Android context unavailable"));
        return;
    }
    const QString authority = m_packageId + QStringLiteral(".qtprovider");
    QJniObject file("java/io/File", "(Ljava/lang/String;)V",
                    QJniObject::fromString(m_readyApkPath).object());
    QJniObject uri = QJniObject::callStaticObjectMethod(
        "androidx/core/content/FileProvider", "getUriForFile",
        "(Landroid/content/Context;Ljava/lang/String;Ljava/io/File;)Landroid/net/Uri;",
        context.object(), QJniObject::fromString(authority).object(), file.object());
    if (!uri.isValid()) {
        emit errorOccurred(tr("could not build installer content URI"));
        return;
    }

    QJniObject packageManager = context.callObjectMethod(
        "getPackageManager", "()Landroid/content/pm/PackageManager;");
    if (QNativeInterface::QAndroidApplication::sdkVersion() >= 26 && packageManager.isValid()
        && !packageManager.callMethod<jboolean>("canRequestPackageInstalls", "()Z")) {
        QJniObject intent("android/content/Intent", "(Ljava/lang/String;)V",
                          QJniObject::fromString("android.settings.MANAGE_UNKNOWN_APP_SOURCES").object());
        QJniObject settingsUri = QJniObject::callStaticObjectMethod(
            "android/net/Uri", "parse", "(Ljava/lang/String;)Landroid/net/Uri;",
            QJniObject::fromString(QStringLiteral("package:%1").arg(m_packageId)).object());
        intent.callObjectMethod("setData", "(Landroid/net/Uri;)Landroid/content/Intent;", settingsUri.object());
        context.callMethod<void>("startActivity", "(Landroid/content/Intent;)V", intent.object());
        emit installConsentRequired();
        return;
    }

    QJniObject intent("android/content/Intent", "(Ljava/lang/String;)V",
                      QJniObject::fromString("android.intent.action.VIEW").object());
    intent.callObjectMethod("setDataAndType",
                            "(Landroid/net/Uri;Ljava/lang/String;)Landroid/content/Intent;",
                            uri.object(),
                            QJniObject::fromString("application/vnd.android.package-archive").object());
    // Intent.addFlags(int) returns Intent; a (I)V callMethod lookup throws
    // NoSuchMethodError and silently skips both flags (installer then dies on
    // the missing NEW_TASK/URI grant).
    intent.callObjectMethod("addFlags", "(I)Landroid/content/Intent;",
                            jint(0x00000001)); // FLAG_GRANT_READ_URI_PERMISSION
    intent.callObjectMethod("addFlags", "(I)Landroid/content/Intent;",
                            jint(0x10000000)); // FLAG_ACTIVITY_NEW_TASK
    context.callMethod<void>("startActivity", "(Landroid/content/Intent;)V", intent.object());
#else
    emit errorOccurred(tr("in-app install is only supported on Android"));
#endif
}

void AndroidUpdater::finishWithError(const QString &message)
{
    const bool automatic = m_automaticRun;
    scheduleAfter(false);
    setBusy(false);
    m_automaticRun = false;
    // R55/R64: background checks never print errors on the owner's screen.
    if (automatic)
        emit automaticCheckFailed(message);
    else
        emit errorOccurred(message);
}
