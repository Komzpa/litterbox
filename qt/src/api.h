#pragma once

#include <QHash>
#include <QJSValue>
#include <QJsonObject>
#include <QJsonValue>
#include <QNetworkRequest>
#include <QObject>
#include <QPointer>
#include <QVariantMap>
#include <QThreadPool>

class QNetworkAccessManager;
class QNetworkReply;
class QJSEngine;

// Api exposes the Litterbox server contract to QML as a small request
// object: get/post/del return a request id answered asynchronously by
// requestFinished/requestFailed signals. Bearer auth is sent whenever a
// token is set; the dev server takes the tenant from the connection
// instead, in which case the token stays empty.
class Api : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString baseUrl READ baseUrl WRITE setBaseUrl NOTIFY baseUrlChanged)
    Q_PROPERTY(QString localBaseUrl READ localBaseUrl WRITE setLocalBaseUrl NOTIFY localBaseUrlChanged)
    Q_PROPERTY(QString activeBaseUrl READ activeBaseUrl NOTIFY activeBaseUrlChanged)
    Q_PROPERTY(bool usingLocal READ usingLocal NOTIFY activeBaseUrlChanged)
    Q_PROPERTY(QString serverBuild READ serverBuild NOTIFY serverBuildChanged)
    Q_PROPERTY(QString token READ token WRITE setToken NOTIFY tokenChanged)
    Q_PROPERTY(int clientApi READ clientApi CONSTANT)
public:
    explicit Api(QObject *parent = nullptr);
    ~Api() override;

    QString baseUrl() const;
    void setBaseUrl(const QString &url);
    QString localBaseUrl() const;
    void setLocalBaseUrl(const QString &url);
    QString activeBaseUrl() const;
    bool usingLocal() const { return m_usingLocal; }
    QString serverBuild() const { return m_serverBuild; }
    QString expectedServerId() const { return m_expectedServerId; }
    void setExpectedServerId(const QString &id);
    QString token() const;
    void setToken(const QString &token);
    int clientApi() const { return 1; }
    // Server URL precedence: test-profile URL, then LB_SERVER env (when set
    // and non-empty), then the QSettings server_url saved at enrollment,
    // then the compiled LB_DEFAULT_SERVER_URL default (never 127.0.0.1).
    static QString resolveBaseUrl(bool testProfileMode, const QString &testServerUrl,
                                  const QString &envUrl, const QString &settingsUrl,
                                  const QString &compiledDefault);
    static QString resolveLocalBaseUrl(bool testProfileMode, const QString &envUrl,
                                       const QString &envLocalUrl, bool hasSettingsLocal,
                                       const QString &settingsLocalUrl,
                                       const QString &compiledLocalDefault);

    Q_INVOKABLE void probeLocalServer();
    Q_INVOKABLE void fallbackToPrimary();
    Q_INVOKABLE void closeStream(int requestId);

    Q_INVOKABLE int get(const QString &path, const QJSValue &callback = QJSValue());
    Q_INVOKABLE int post(const QString &path, const QJsonObject &body = QJsonObject(),
                         const QJSValue &callback = QJSValue());
    Q_INVOKABLE int del(const QString &path, const QJSValue &callback = QJSValue());
    // R67: authenticated binary GET for card-scoped sender photos. Answers
    // with requestFinishedBytes (bytes + contentType) or requestFailed; the
    // JSON signals never fire for this id. Bearer auth reuses buildRequest.
    Q_INVOKABLE int getBytes(const QString &path);
    void setEngine(QJSEngine *engine) { m_engine = engine; }
    // Streaming GET for the tenant-scoped SSE endpoint; consumers parse
    // streamLine and reconnect on streamFinished.
    Q_INVOKABLE int stream(const QString &path);

signals:
    void baseUrlChanged();
    void localBaseUrlChanged();
    void activeBaseUrlChanged();
    void serverBuildChanged(const QString &build);
    void serverIdChanged(const QString &serverId);
    void tokenChanged();
    void requestFinished(int requestId, const QJsonValue &data, int statusCode);
    void requestFailed(int requestId, int statusCode, const QString &error, const QJsonValue &data = QJsonValue());
    // R67: binary answer for getBytes ids (sender-photo bytes + content
    // type). requestFinished never fires for these ids.
    void requestFinishedBytes(int requestId, const QByteArray &data, const QString &contentType, int statusCode);
    void streamLine(int requestId, const QString &line);
    void streamFinished(int requestId, const QString &error);

private:
    QNetworkRequest buildRequest(const QString &path) const;
    void inspectResponseHeaders(QNetworkReply *reply, bool usedLocal, int status);
    void abortProbe();
    void trackJsonReply(int id, QNetworkReply *reply, bool usedLocal);
    void trackBytesReply(int id, QNetworkReply *reply, bool usedLocal);
    void trackStreamReply(int id, QNetworkReply *reply, bool usedLocal);

    QNetworkAccessManager *m_nam;
    QString m_baseUrl;
    QString m_localBaseUrl;
    QString m_expectedServerId;
    QString m_serverBuild;
    bool m_usingLocal = false;
    QPointer<QNetworkReply> m_probeReply;
    QString m_token;
    int m_nextId = 1;
    QJSEngine *m_engine = nullptr;
    QHash<int, QJSValue> m_callbacks;
    QHash<int, QPointer<QNetworkReply>> m_jsonReplies;
    QHash<int, QPointer<QNetworkReply>> m_bytesReplies;
    QHash<int, QPointer<QNetworkReply>> m_streamReplies;
    QThreadPool m_jsonPool;
};
