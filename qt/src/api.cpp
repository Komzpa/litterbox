#include "api.h"

#include <QJSEngine>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>

Api::Api(QObject *parent)
    : QObject(parent)
    , m_nam(new QNetworkAccessManager(this))
{
    m_jsonPool.setMaxThreadCount(1);
}

Api::~Api()
{
    abortProbe();
    m_jsonPool.waitForDone();
}

QString Api::baseUrl() const { return m_baseUrl; }

void Api::setBaseUrl(const QString &url)
{
    if (m_baseUrl == url)
        return;
    const QString prevActive = activeBaseUrl();
    abortProbe();
    m_usingLocal = false;
    m_baseUrl = url;
    if (!m_expectedServerId.isEmpty()) {
        m_expectedServerId.clear();
        emit serverIdChanged(m_expectedServerId);
    }
    emit baseUrlChanged();
    if (activeBaseUrl() != prevActive)
        emit activeBaseUrlChanged();
}

QString Api::localBaseUrl() const { return m_localBaseUrl; }

void Api::setLocalBaseUrl(const QString &url)
{
    QString normalized = url.trimmed();
    while (normalized.endsWith(QLatin1Char('/')))
        normalized.chop(1);
    if (m_localBaseUrl == normalized)
        return;
    const QString prevActive = activeBaseUrl();
    abortProbe();
    m_usingLocal = false;
    m_localBaseUrl = normalized;
    emit localBaseUrlChanged();
    if (activeBaseUrl() != prevActive)
        emit activeBaseUrlChanged();
    if (!m_localBaseUrl.isEmpty() && !m_expectedServerId.isEmpty())
        probeLocalServer();
}

QString Api::activeBaseUrl() const
{
    return (m_usingLocal && !m_localBaseUrl.isEmpty()) ? m_localBaseUrl : m_baseUrl;
}

void Api::setExpectedServerId(const QString &id)
{
    const QString trimmed = id.trimmed();
    if (m_expectedServerId == trimmed)
        return;
    m_expectedServerId = trimmed;
    if (m_expectedServerId.isEmpty())
        fallbackToPrimary();
    emit serverIdChanged(m_expectedServerId);
}

QString Api::resolveBaseUrl(bool testProfileMode, const QString &testServerUrl,
                             const QString &envUrl, const QString &settingsUrl,
                             const QString &compiledDefault)
{
    if (testProfileMode)
        return testServerUrl;
    if (!envUrl.isEmpty())
        return envUrl;
    if (!settingsUrl.isEmpty())
        return settingsUrl;
    return compiledDefault;
}

QString Api::resolveLocalBaseUrl(bool testProfileMode, const QString &envUrl,
                                  const QString &envLocalUrl, bool hasSettingsLocal,
                                  const QString &settingsLocalUrl,
                                  const QString &compiledLocalDefault)
{
    if (testProfileMode)
        return envLocalUrl.trimmed();
    if (!envLocalUrl.trimmed().isEmpty())
        return envLocalUrl.trimmed();
    if (!envUrl.trimmed().isEmpty())
        return {};
    if (hasSettingsLocal)
        return settingsLocalUrl.trimmed();
    return compiledLocalDefault.trimmed();
}

QString Api::token() const { return m_token; }

void Api::setToken(const QString &token)
{
    if (m_token == token)
        return;
    m_token = token;
    emit tokenChanged();
}

void Api::abortProbe()
{
    if (!m_probeReply)
        return;
    QNetworkReply *reply = m_probeReply;
    m_probeReply = nullptr;
    disconnect(reply, nullptr, this, nullptr);
    reply->abort();
    reply->deleteLater();
}

void Api::fallbackToPrimary()
{
    if (!m_usingLocal)
        return;
    m_usingLocal = false;
    emit activeBaseUrlChanged();
}

void Api::probeLocalServer()
{
    QString primary = m_baseUrl;
    while (primary.endsWith(QLatin1Char('/')))
        primary.chop(1);
    if (m_localBaseUrl.isEmpty() || m_localBaseUrl == primary || m_expectedServerId.isEmpty() || m_probeReply)
        return;
    QNetworkRequest request(QUrl(m_localBaseUrl + QStringLiteral("/v1/version")));
    request.setRawHeader("Accept", "application/json");
    request.setRawHeader("X-Litterbox-Api", QByteArray::number(clientApi()));
    request.setTransferTimeout(1000);
    QNetworkReply *reply = m_nam->get(request);
    m_probeReply = reply;
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        if (m_probeReply == reply)
            m_probeReply = nullptr;
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const bool okNetwork = reply->error() == QNetworkReply::NoError && status == 200;
        const QString buildHeader = QString::fromUtf8(reply->rawHeader("X-Litterbox-Build")).trimmed();
        const QByteArray body = reply->readAll();
        reply->deleteLater();
        if (!okNetwork) {
            fallbackToPrimary();
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(body);
        if (!doc.isObject()) {
            fallbackToPrimary();
            return;
        }
        const QJsonObject obj = doc.object();
        const int api = obj.value(QStringLiteral("api")).toInt(-1);
        const QString serverId = obj.value(QStringLiteral("server_id")).toString().trimmed();
        if (api != clientApi() || m_expectedServerId.isEmpty() || serverId != m_expectedServerId) {
            fallbackToPrimary();
            return;
        }
        const QString build = !buildHeader.isEmpty() ? buildHeader : obj.value(QStringLiteral("server_build")).toString().trimmed();
        if (!build.isEmpty() && build != m_serverBuild) {
            m_serverBuild = build;
            emit serverBuildChanged(m_serverBuild);
        }
        if (!m_usingLocal) {
            m_usingLocal = true;
            emit activeBaseUrlChanged();
        }
    });
}

void Api::closeStream(int requestId)
{
    QPointer<QNetworkReply> reply = m_streamReplies.take(requestId);
    if (!reply)
        return;
    disconnect(reply, nullptr, this, nullptr);
    reply->abort();
    reply->deleteLater();
}

void Api::inspectResponseHeaders(QNetworkReply *reply, bool usedLocal, int status)
{
    if (!reply || status < 200 || status >= 400)
        return;
    const QString build = QString::fromUtf8(reply->rawHeader("X-Litterbox-Build")).trimmed();
    if (!build.isEmpty() && build != m_serverBuild) {
        m_serverBuild = build;
        emit serverBuildChanged(m_serverBuild);
    }
    if (!usedLocal) {
        const QString serverId = QString::fromUtf8(reply->rawHeader("X-Litterbox-Server-Id")).trimmed();
        if (!serverId.isEmpty() && serverId != m_expectedServerId) {
            m_expectedServerId = serverId;
            emit serverIdChanged(m_expectedServerId);
            probeLocalServer();
        }
    }
}

QNetworkRequest Api::buildRequest(const QString &path) const
{
    const QUrl url = path.startsWith(QStringLiteral("http")) ? QUrl(path) : QUrl(activeBaseUrl() + path);
    QNetworkRequest request(url);
    request.setRawHeader("Accept", "application/json");
    request.setRawHeader("X-Litterbox-Api", QByteArray::number(clientApi()));
    if (!m_token.isEmpty())
        request.setRawHeader("Authorization", "Bearer " + m_token.toUtf8());
    return request;
}

namespace {
// QJSEngine::toScriptValue(QVariantList) produces a value that stringifies
// like an array but fails Array.isArray, so convert explicitly. newArray /
// newObject always yield genuine JS values.
QJSValue jsonToJs(QJSEngine *engine, const QJsonValue &value)
{
    if (value.isArray()) {
        const QJsonArray array = value.toArray();
        QJSValue result = engine->newArray(array.size());
        for (qsizetype i = 0; i < array.size(); ++i)
            result.setProperty(i, jsonToJs(engine, array.at(i)));
        return result;
    }
    if (value.isObject()) {
        const QJsonObject object = value.toObject();
        QJSValue result = engine->newObject();
        for (auto it = object.begin(); it != object.end(); ++it)
            result.setProperty(it.key(), jsonToJs(engine, it.value()));
        return result;
    }
    if (value.isString())
        return QJSValue(value.toString());
    if (value.isBool())
        return QJSValue(value.toBool());
    if (value.isDouble())
        return QJSValue(value.toDouble());
    return QJSValue(QJSValue::NullValue);
}
} // namespace

void Api::trackJsonReply(int id, QNetworkReply *reply, bool usedLocal)
{
    m_jsonReplies.insert(id, reply);
    connect(reply, &QNetworkReply::finished, this, [this, id, reply, usedLocal]() {
        m_jsonReplies.remove(id);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto netError = reply->error();
        inspectResponseHeaders(reply, usedLocal, status);
        const QByteArray body = reply->readAll();
        const QString transportError = netError != QNetworkReply::NoError ? reply->errorString() : QString();
        reply->deleteLater();
        if (status == 0 && netError != QNetworkReply::NoError && netError != QNetworkReply::OperationCanceledError && usedLocal && m_usingLocal)
            fallbackToPrimary();
        m_jsonPool.start([this, id, status, body, transportError] {
            QString error;
            QJsonValue data(QJsonValue::Undefined);
            if (status < 200 || status >= 300) {
                error = status != 0 ? QStringLiteral("HTTP %1: %2").arg(status).arg(QString::fromUtf8(body.left(200))) : transportError;
                const QJsonDocument doc = QJsonDocument::fromJson(body);
                if (doc.isObject()) data = doc.object();
            } else if (!transportError.isEmpty()) {
                error = transportError;
            } else if (!body.trimmed().isEmpty()) {
                QJsonParseError parseError{};
                const QJsonDocument doc = QJsonDocument::fromJson(body, &parseError);
                if (parseError.error != QJsonParseError::NoError)
                    error = QStringLiteral("invalid JSON: %1").arg(parseError.errorString());
                else
                    data = doc.isArray() ? QJsonValue(doc.array()) : QJsonValue(doc.object());
            }
            // QJSValue and model consumers remain owned by the GUI thread.
            QMetaObject::invokeMethod(this, [this, id, status, data, error] {
                const QJSValue callback = m_callbacks.take(id);
                if (!error.isEmpty()) {
                    if (callback.isCallable() && m_engine)
                        callback.call({m_engine->newErrorObject(QJSValue::GenericError, error), QJSValue(QJSValue::NullValue)});
                    emit requestFailed(id, status, error, data);
                    return;
                }
                if (callback.isCallable() && m_engine) {
                    QJSValue response = m_engine->newObject();
                    response.setProperty(QStringLiteral("status"), status);
                    response.setProperty(QStringLiteral("body"), data.isUndefined() ? QJSValue(true) : jsonToJs(m_engine, data));
                    callback.call({QJSValue(QJSValue::NullValue), response});
                }
                emit requestFinished(id, data, status);
            }, Qt::QueuedConnection);
        });
    });
}
void Api::trackBytesReply(int id, QNetworkReply *reply, bool usedLocal)
{
    // R67: binary sender-photo download. Bounded on the device (1 MiB cap);
    // the server already enforces 512 KiB + DecodeConfig. No body bytes in
    // logs; errors carry status only, never the card id or address (the
    // caller maps ids without logging them here).
    m_bytesReplies.insert(id, reply);
    connect(reply, &QNetworkReply::finished, this, [this, id, reply, usedLocal]() {
        m_bytesReplies.remove(id);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto netError = reply->error();
        inspectResponseHeaders(reply, usedLocal, status);
        const QString contentType = reply->header(QNetworkRequest::ContentTypeHeader).toString();
        const QByteArray body = reply->readAll();
        const QString transportError = netError != QNetworkReply::NoError ? reply->errorString() : QString();
        reply->deleteLater();
        if (status == 0 && netError != QNetworkReply::NoError && netError != QNetworkReply::OperationCanceledError && usedLocal && m_usingLocal)
            fallbackToPrimary();
        QMetaObject::invokeMethod(this, [this, id, status, body, contentType, transportError] {
            if (status < 200 || status >= 300 || body.isEmpty() || body.size() > (1 << 20)) {
                const QString error = status != 0 ? QStringLiteral("HTTP %1").arg(status) : transportError;
                emit requestFailed(id, status, error);
                return;
            }
            emit requestFinishedBytes(id, body, contentType, status);
        }, Qt::QueuedConnection);
    });
}

void Api::trackStreamReply(int id, QNetworkReply *reply, bool usedLocal)
{
    m_streamReplies.insert(id, reply);
    QByteArray *buffer = new QByteArray;
    connect(reply, &QNetworkReply::metaDataChanged, this, [this, reply, usedLocal]() {
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        inspectResponseHeaders(reply, usedLocal, status);
    });
    connect(reply, &QNetworkReply::readyRead, this, [this, id, reply, buffer]() {
        buffer->append(reply->readAll());
        for (qsizetype pos = buffer->indexOf('\n'); pos != -1; pos = buffer->indexOf('\n')) {
            const QString line = QString::fromUtf8(buffer->left(pos).trimmed());
            buffer->remove(0, pos + 1);
            emit streamLine(id, line);
        }
    });
    connect(reply, &QNetworkReply::finished, this, [this, id, reply, buffer, usedLocal]() {
        m_streamReplies.remove(id);
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const auto netError = reply->error();
        const QString error = status != 0 && (status < 200 || status >= 300)
            ? QStringLiteral("HTTP %1").arg(status)
            : netError != QNetworkReply::NoError ? reply->errorString() : QString();
        reply->deleteLater();
        delete buffer;
        if (status == 0 && netError != QNetworkReply::NoError && netError != QNetworkReply::OperationCanceledError && usedLocal && m_usingLocal)
            fallbackToPrimary();
        emit streamFinished(id, error);
    });
}

int Api::get(const QString &path, const QJSValue &callback)
{
    const int id = m_nextId++;
    if (callback.isCallable()) m_callbacks.insert(id, callback);
    const bool usedLocal = m_usingLocal && !m_localBaseUrl.isEmpty() && !path.startsWith(QStringLiteral("http"));
    QNetworkRequest request = buildRequest(path);
    // The store retains a body request's identity until this reply actually
    // finishes, including across reconnects. Abort stalled transfers here so
    // retry can release its slot without overlapping the old HTTP request.
    if (path.startsWith(QStringLiteral("/v1/cards/")) && path.endsWith(QStringLiteral("/body")))
        request.setTransferTimeout(60000);
    // Snapshot identities gate event refreshes until the reply finishes.
    if (path == QStringLiteral("/v1/cards"))
        request.setTransferTimeout(30000);
    // Keep callback-driven UI loads ahead of signal-only cache prefetches.
    request.setPriority(callback.isCallable() ? QNetworkRequest::HighPriority : QNetworkRequest::LowPriority);
    trackJsonReply(id, m_nam->get(request), usedLocal);
    return id;
}

int Api::post(const QString &path, const QJsonObject &body, const QJSValue &callback)
{
    const bool usedLocal = m_usingLocal && !m_localBaseUrl.isEmpty() && !path.startsWith(QStringLiteral("http"));
    QNetworkRequest request = buildRequest(path);
    request.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    if (path == QStringLiteral("/v1/diagnostics/crashes")) request.setTransferTimeout(15000);
    const int id = m_nextId++;
    if (callback.isCallable()) m_callbacks.insert(id, callback);
    trackJsonReply(id, m_nam->post(request, QJsonDocument(body).toJson(QJsonDocument::Compact)), usedLocal);
    return id;
}

int Api::del(const QString &path, const QJSValue &callback)
{
    const int id = m_nextId++;
    if (callback.isCallable()) m_callbacks.insert(id, callback);
    const bool usedLocal = m_usingLocal && !m_localBaseUrl.isEmpty() && !path.startsWith(QStringLiteral("http"));
    trackJsonReply(id, m_nam->deleteResource(buildRequest(path)), usedLocal);
    return id;
}
int Api::getBytes(const QString &path)
{
    const int id = m_nextId++;
    const bool usedLocal = m_usingLocal && !m_localBaseUrl.isEmpty() && !path.startsWith(QStringLiteral("http"));
    QNetworkRequest request = buildRequest(path);
    request.setPriority(QNetworkRequest::LowPriority);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    trackBytesReply(id, m_nam->get(request), usedLocal);
    return id;
}

int Api::stream(const QString &path)
{
    const bool usedLocal = m_usingLocal && !m_localBaseUrl.isEmpty() && !path.startsWith(QStringLiteral("http"));
    QNetworkRequest request = buildRequest(path);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    const int id = m_nextId++;
    trackStreamReply(id, m_nam->get(request), usedLocal);
    return id;
}
