#include "share_service.hpp"

#include "../core/util.hpp"

#include "qfile.h"
#include "qfileinfo.h"
#include "qhostaddress.h"
#include "qnetworkinterface.h"
#include "qprocess.h"
#include "qregularexpression.h"
#include "qtcpserver.h"
#include "qtcpsocket.h"
#include "qtimer.h"

#include <qrencode.h>

#include <format>

namespace loaf {

    CShareService::CShareService(QObject* parent) : QObject(parent) {}

    CShareService::~CShareService() {
        stopShare();
    }

    SQrMatrix CShareService::encodeQr(std::string_view text) {
        SQrMatrix result;
        if (text.empty())
            return result;
        const std::string owned(text);
        QRcode*           qr = QRcode_encodeString(owned.c_str(), 0, QR_ECLEVEL_M, QR_MODE_8, 1);
        if (qr == nullptr)
            return result;
        result.size = qr->width;
        result.bits.reserve(static_cast<std::size_t>(qr->width) * static_cast<std::size_t>(qr->width));
        for (int i = 0; i < qr->width * qr->width; ++i)
            result.bits.push_back((qr->data[i] & 1U) != 0U ? '1' : '0');
        QRcode_free(qr);
        return result;
    }

    QVariantMap CShareService::encodeQrVariant(const QString& text) {
        const SQrMatrix m = encodeQr(text.toStdString());
        QVariantMap     out;
        out.insert(QStringLiteral("size"), m.size);
        out.insert(QStringLiteral("bits"), QString::fromStdString(m.bits));
        return out;
    }

    QString CShareService::localLanAddress() {
        for (const QNetworkInterface& iface : QNetworkInterface::allInterfaces()) {
            if (!iface.flags().testFlag(QNetworkInterface::IsUp) || !iface.flags().testFlag(QNetworkInterface::IsRunning) || iface.flags().testFlag(QNetworkInterface::IsLoopBack))
                continue;
            for (const QNetworkAddressEntry& entry : iface.addressEntries()) {
                const QHostAddress ip = entry.ip();
                if (ip.protocol() == QAbstractSocket::IPv4Protocol && !ip.isLoopback())
                    return ip.toString();
            }
        }
        return QStringLiteral("127.0.0.1");
    }

    bool CShareService::isActive() const {
        return mServer != nullptr && mServer->isListening();
    }

    TResult<QString> CShareService::startShare(const SShareConfig& config) {
        stopShare();
        std::error_code ec;
        if (!std::filesystem::exists(config.targetPath, ec) || ec)
            return std::unexpected(SError::notFound("share target does not exist"));

        mConfig                     = config;
        mRequestCount               = 0;
        mServer                     = new QTcpServer(this);
        const QHostAddress bindAddr = config.useCloudflared ? QHostAddress::LocalHost : QHostAddress::AnyIPv4;
        if (!mServer->listen(bindAddr, 0)) {
            const std::string err = mServer->errorString().toStdString();
            stopShare();
            return std::unexpected(SError::io(err));
        }
        QObject::connect(mServer, &QTcpServer::newConnection, this, &CShareService::handleConnection);

        const quint16 port = mServer->serverPort();
        mShareUrl          = QStringLiteral("http://%1:%2/").arg(localLanAddress()).arg(port);

        if (config.expirySeconds > 0) {
            mExpiryTimer = new QTimer(this);
            mExpiryTimer->setSingleShot(true);
            QObject::connect(mExpiryTimer, &QTimer::timeout, this, &CShareService::stopShare);
            mExpiryTimer->start(static_cast<int>(std::min<std::uint64_t>(config.expirySeconds, 86400ULL) * 1000ULL));
        }

        if (config.useCloudflared) {
            if (const auto cf = which("cloudflared")) {
                mTunnel = new QProcess(this);
                mTunnel->setProgram(QString::fromStdString(cf->string()));
                mTunnel->setArguments({QStringLiteral("tunnel"), QStringLiteral("--url"), QStringLiteral("http://127.0.0.1:%1").arg(port)});
                QObject::connect(mTunnel, &QProcess::readyReadStandardError, this, [this]() {
                    if (mTunnel == nullptr)
                        return;
                    const QString                   text = QString::fromUtf8(mTunnel->readAllStandardError());
                    static const QRegularExpression re(QStringLiteral(R"(https://[a-zA-Z0-9.-]+\.trycloudflare\.com)"));
                    const auto                      match = re.match(text);
                    if (match.hasMatch()) {
                        mShareUrl = match.captured(0);
                        Q_EMIT shareUrlChanged(mShareUrl);
                    }
                });
                mTunnel->start();
            }
        }

        Q_EMIT shareUrlChanged(mShareUrl);
        return mShareUrl;
    }

    void CShareService::stopShare() {
        const bool wasActive = isActive();
        if (mExpiryTimer != nullptr) {
            mExpiryTimer->stop();
            mExpiryTimer->deleteLater();
            mExpiryTimer = nullptr;
        }
        if (mTunnel != nullptr) {
            mTunnel->kill();
            mTunnel->waitForFinished(1000);
            mTunnel->deleteLater();
            mTunnel = nullptr;
        }
        if (mServer != nullptr) {
            mServer->close();
            mServer->deleteLater();
            mServer = nullptr;
        }
        mShareUrl.clear();
        if (wasActive)
            Q_EMIT shareStopped();
    }

    void CShareService::handleConnection() {
        while (mServer != nullptr && mServer->hasPendingConnections()) {
            QTcpSocket* socket = mServer->nextPendingConnection();
            QObject::connect(socket, &QTcpSocket::readyRead, this, [this, socket]() { serveSocket(socket); });
            QObject::connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
        }
    }

    void CShareService::serveSocket(QTcpSocket* socket) {
        const QByteArray request = socket->readAll();
        if (request.isEmpty())
            return;

        ++mRequestCount;
        if (mConfig.maxRequestsPerMinute > 0 && mRequestCount > mConfig.maxRequestsPerMinute) {
            socket->write("HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\n\r\nRate limit exceeded");
            socket->disconnectFromHost();
            return;
        }

        if (!mConfig.password.empty()) {
            const QByteArray expected = QByteArray::fromStdString("X-Loaf-Password: " + mConfig.password);
            if (!request.contains(expected)) {
                socket->write("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\nPassword required");
                socket->disconnectFromHost();
                return;
            }
        }

        QFile file(QString::fromStdString(mConfig.targetPath.string()));
        if (!file.open(QIODevice::ReadOnly)) {
            socket->write("HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\nNot found");
            socket->disconnectFromHost();
            return;
        }
        const QByteArray  body   = file.readAll();
        const QString     fname  = QFileInfo(file).fileName();
        const std::string header = std::format("HTTP/1.1 200 OK\r\n"
                                               "Content-Type: application/octet-stream\r\n"
                                               "Content-Disposition: attachment; filename=\"{}\"\r\n"
                                               "Content-Length: {}\r\n"
                                               "Connection: close\r\n\r\n",
                                               fname.toStdString(), body.size());
        socket->write(header.data(), static_cast<qint64>(header.size()));
        socket->write(body);
        socket->disconnectFromHost();
    }

} // namespace loaf
