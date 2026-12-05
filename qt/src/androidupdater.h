#pragma once

#include <QByteArray>
#include <QObject>
#include <QString>
#include <QTimer>

class QFile;
class QNetworkAccessManager;
class QNetworkReply;
class QNetworkRequest;

// Downloads and verifies the Android release described by the authenticated,
// same-origin Litterbox update API. The manifest's version is the monotonic
// Android versionCode in decimal form.
class AndroidUpdater : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString baseUrl READ baseUrl WRITE setBaseUrl NOTIFY baseUrlChanged)
    Q_PROPERTY(QString token READ token WRITE setToken NOTIFY tokenChanged)
    Q_PROPERTY(QString packageId READ packageId WRITE setPackageId NOTIFY packageIdChanged)
    Q_PROPERTY(int installedVersionCode READ installedVersionCode WRITE setInstalledVersionCode NOTIFY installedVersionCodeChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(bool supported READ supported CONSTANT)
    // R64: automatic checks run silently; `automatic` is true while one runs.
    Q_PROPERTY(bool online READ online WRITE setOnline NOTIFY onlineChanged)
    Q_PROPERTY(bool automatic READ automatic NOTIFY busyChanged)
    Q_PROPERTY(QString readyVersion READ readyVersion NOTIFY readyVersionChanged)
    Q_PROPERTY(qint64 downloadedBytes READ downloadedBytes NOTIFY progressChanged)
    Q_PROPERTY(qint64 totalBytes READ totalBytes NOTIFY progressChanged)
    Q_PROPERTY(int downloadPercent READ downloadPercent NOTIFY progressChanged)
public:
    explicit AndroidUpdater(QObject *parent = nullptr);
    ~AndroidUpdater() override;

    QString baseUrl() const;
    void setBaseUrl(const QString &url);
    QString token() const;
    void setToken(const QString &token);
    QString packageId() const;
    void setPackageId(const QString &packageId);
    int installedVersionCode() const;
    void setInstalledVersionCode(int versionCode);
    bool busy() const;
    bool supported() const;
    bool online() const { return m_online; }
    void setOnline(bool online);
    bool automatic() const { return m_busy && m_automaticRun; }
    QString readyVersion() const { return m_readyVersion; }
    qint64 downloadedBytes() const { return m_downloadedBytes; }
    qint64 totalBytes() const { return m_totalBytes; }
    int downloadPercent() const { return m_downloadPercent; }

    // R64 schedule: success waits kAutoSuccessIntervalMs; failures back off
    // from kAutoFailureBaseMs doubling up to the success interval.
    static constexpr qint64 kAutoSuccessIntervalMs = 6LL * 60 * 60 * 1000;
    static constexpr qint64 kAutoFailureBaseMs = 15LL * 60 * 1000;
    // Periodic timer for checks while running; 0 disables it (tests, desktop).
    void setAutoCheckPeriod(int milliseconds);
    // Test hook: a fixed wall clock in ms; negative restores the real clock.
    void setClockForTesting(qint64 nowMs) { m_clockOverrideMs = nowMs; }
    qint64 nextAutomaticCheckMs() const { return m_nextAutoCheckMs; }

    Q_INVOKABLE void checkForUpdates();
    // Start/resume/periodic trigger: silent, rate limited, skipped offline.
    Q_INVOKABLE bool checkAutomatically();
    Q_INVOKABLE void notifyServerBuildChanged(const QString &build);
    Q_INVOKABLE bool readInstalledVersionCode();
    Q_INVOKABLE void installDownloadedUpdate();

signals:
    void baseUrlChanged();
    void tokenChanged();
    void packageIdChanged();
    void installedVersionCodeChanged();
    void busyChanged();
    void progressChanged();
    void transportFailed();
    void noUpdateAvailable();
    void updateReady(const QString &version, const QString &sha256);
    void installConsentRequired();
    void errorOccurred(const QString &message);
    void automaticCheckFailed(const QString &message);
    void onlineChanged();
    void readyVersionChanged();

private:
    QNetworkRequest buildRequest(const QString &path, const QByteArray &accept) const;
    void setBusy(bool value);
    void onManifestReadyRead();
    void onManifestFinished();
    void startDownload(const QString &relativePath);
    bool prepareDownloadFile();
    void updateProgress(qint64 downloaded, qint64 total);
    void resetProgress();
    void onDownloadReadyRead();
    void onDownloadFinished();
    void finishWithError(const QString &message);
    void discardDownload(bool deletePart = false);
    void discardReady();
    void finishNoUpdate();
    void finishReady();
    void scheduleAfter(bool success);
    qint64 nowMs() const;
    bool startCheck(bool automatic);

    QNetworkAccessManager *m_nam;
    QNetworkReply *m_manifestReply = nullptr;
    QNetworkReply *m_downloadReply = nullptr;
    QFile *m_partFile = nullptr;
    QString m_baseUrl;
    QString m_token;
    QString m_packageId;
    int m_installedVersionCode = 0;
    bool m_busy = false;
    QString m_pendingVersion;
    QString m_pendingSha256;
    QString m_pendingRelativePath;
    QString m_apkPath;
    QString m_partPath;
    qint64 m_resumeOffset = 0;
    bool m_filePrepared = false;
    QByteArray m_manifestBody;
    bool m_manifestTooLarge = false;
    qint64 m_downloadedBytes = 0;
    qint64 m_totalBytes = 0;
    int m_downloadPercent = -1;
    QString m_downloadError;
    QString m_lastServerBuild;
    // Verified APK kept between checks so one version is downloaded once.
    QString m_readyVersion;
    QString m_readySha256;
    QString m_readyApkPath;
    bool m_online = true;
    bool m_automaticRun = false;
    int m_autoFailures = 0;
    qint64 m_nextAutoCheckMs = 0;
    qint64 m_clockOverrideMs = -1;
    QTimer m_autoTimer;
};
