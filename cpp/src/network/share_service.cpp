#include "share_service.hpp"

#include "../core/util.hpp"

#include "qhostaddress.h"
#include "qnetworkinterface.h"
#include "qprocess.h"
#include "qregularexpression.h"
#include "qtcpserver.h"
#include "qtcpsocket.h"
#include "qtimer.h"

#include <qrencode.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <cerrno>
#include <csignal>
#include <fcntl.h>
#include <format>
#include <map>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>

namespace loaf {

    namespace {

        constexpr qsizetype   kMaxHeaderBytes       = 8 * 1024;
        constexpr std::size_t kStreamChunkBytes     = 64 * 1024;
        constexpr qint64      kHighWaterBufferBytes = 256 * 1024;
        constexpr qsizetype   kMaxTunnelStderrChars = 16 * 1024;

        struct SQrCodeDeleter {
            void operator()(QRcode* qr) const noexcept {
                if (qr != nullptr)
                    QRcode_free(qr);
            }
        };

        std::string toLowerAscii(std::string_view s) {
            std::string out(s);
            for (char& ch : out)
                ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
            return out;
        }

        std::string_view trimAscii(std::string_view s) {
            while (!s.empty() && (s.front() == ' ' || s.front() == '\t' || s.front() == '\r' || s.front() == '\n'))
                s.remove_prefix(1);
            while (!s.empty() && (s.back() == ' ' || s.back() == '\t' || s.back() == '\r' || s.back() == '\n'))
                s.remove_suffix(1);
            return s;
        }

        std::string percentEncodeRfc5987(std::string_view raw) {
            std::string out;
            out.reserve(raw.size());
            for (const char ch : raw) {
                const auto b = static_cast<unsigned char>(ch);
                if ((b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '-' || b == '.' || b == '_' || b == '~')
                    out.push_back(static_cast<char>(b));
                else
                    out += std::format("%{:02X}", static_cast<unsigned int>(b));
            }
            return out;
        }

        constexpr std::string_view kAgplSourceHeader = "Link: <https://github.com/m-uvex/loaf-fm>; rel=\"source\"\r\n"
                                                       "X-Loaf-License: AGPL-3.0-or-later\r\n";

        void                       writeErrorAndClose(QTcpSocket* socket, std::string_view statusLine, std::string_view body, std::string_view extraHeaders = {}) {
            const std::string resp = std::format("HTTP/1.1 {}\r\n"
                                                                                             "Content-Type: text/plain; charset=utf-8\r\n"
                                                                                             "Content-Length: {}\r\n"
                                                                                             "{}"
                                                                                             "{}"
                                                                                             "Connection: close\r\n\r\n"
                                                                                             "{}",
                                                                       statusLine, body.size(), kAgplSourceHeader, extraHeaders, body);
            socket->write(resp.data(), static_cast<qint64>(resp.size()));
            socket->disconnectFromHost();
        }

    } // namespace

    struct CShareService::SClientState {
        QByteArray buffer;
        bool       handled = false;
        CScopedFd  fileFd;
        bool       eof = false;
    };

    CShareService::CShareService(QObject* parent) : QObject(parent) {}

    CShareService::~CShareService() {
        stopShare();
    }

    bool CShareService::constantTimeEqual(std::string_view a, std::string_view b) {
        const std::size_t     maxLen = std::max(a.size(), b.size());
        volatile unsigned int diff   = static_cast<unsigned int>(a.size() ^ b.size());
        for (std::size_t i = 0; i < maxLen; ++i) {
            const unsigned char ca = i < a.size() ? static_cast<unsigned char>(a[i]) : 0U;
            const unsigned char cb = i < b.size() ? static_cast<unsigned char>(b[i]) : 0U;
            diff |= static_cast<unsigned int>(ca ^ cb);
        }
        return diff == 0U;
    }

    std::string CShareService::sanitizeDispositionFilename(std::string_view rawName) {
        std::string out;
        out.reserve(rawName.size());
        for (const char ch : rawName) {
            const auto b = static_cast<unsigned char>(ch);
            if (b < 0x20U || b == 0x7FU || ch == '"' || ch == '\\' || ch == '/' || ch == ';')
                continue;
            out.push_back(ch);
        }
        if (out.empty())
            return "download";
        return out;
    }

    SQrMatrix CShareService::encodeQr(std::string_view text) {
        SQrMatrix result;
        if (text.empty())
            return result;
        const std::string                       owned(text);
        std::unique_ptr<QRcode, SQrCodeDeleter> qr(QRcode_encodeString(owned.c_str(), 0, QR_ECLEVEL_M, QR_MODE_8, 1));
        if (!qr)
            return result;
        result.size = qr->width;
        result.bits.reserve(static_cast<std::size_t>(qr->width) * static_cast<std::size_t>(qr->width));
        for (int i = 0; i < qr->width * qr->width; ++i)
            result.bits.push_back((qr->data[i] & 1U) != 0U ? '1' : '0');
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
        struct stat st{};
        if (::lstat(config.targetPath.c_str(), &st) != 0)
            return std::unexpected(SError::notFound("share target does not exist"));
        if (!S_ISREG(st.st_mode))
            return std::unexpected(SError::invalidArgument("only regular files can be shared directly"));

        mConfig = config;
        mRequestTimes.clear();
        mTunnelStderr.clear();
        mTunnelUrl.clear();
        mServer                     = new QTcpServer(this);
        const QHostAddress bindAddr = config.useCloudflared ? QHostAddress::LocalHost : QHostAddress::AnyIPv4;
        if (!mServer->listen(bindAddr, 0)) {
            const std::string err = mServer->errorString().toStdString();
            stopShare();
            return std::unexpected(SError::io(err));
        }
        QObject::connect(mServer, &QTcpServer::newConnection, this, &CShareService::handleConnection);

        const quint16 port = mServer->serverPort();
        mLanUrl            = QStringLiteral("http://%1:%2/").arg(localLanAddress()).arg(port);
        mShareUrl          = mLanUrl;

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
                mTunnel->setChildProcessModifier([]() { (void)::prctl(PR_SET_PDEATHSIG, SIGTERM); });
                QObject::connect(mTunnel, &QProcess::readyReadStandardError, this, [this]() {
                    if (mTunnel == nullptr)
                        return;
                    mTunnelStderr.append(QString::fromUtf8(mTunnel->readAllStandardError()));
                    if (mTunnelStderr.size() > kMaxTunnelStderrChars)
                        mTunnelStderr = mTunnelStderr.right(kMaxTunnelStderrChars);
                    static const QRegularExpression re(QStringLiteral(R"(https://[a-zA-Z0-9.-]+\.trycloudflare\.com)"));
                    const auto                      match = re.match(mTunnelStderr);
                    if (match.hasMatch()) {
                        const QString foundUrl = match.captured(0);
                        if (mTunnelUrl != foundUrl) {
                            mTunnelUrl = foundUrl;
                            mShareUrl  = mTunnelUrl;
                            Q_EMIT shareUrlChanged(mShareUrl);
                        }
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
        // Detach the client map before aborting sockets because abort() emits disconnected synchronously.
        const auto clients = std::exchange(mClients, {});
        for (auto it = clients.cbegin(); it != clients.cend(); ++it) {
            if (it.key() != nullptr)
                it.key()->abort();
        }
        mRequestTimes.clear();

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
        mLanUrl.clear();
        mTunnelUrl.clear();
        mTunnelStderr.clear();
        if (wasActive)
            Q_EMIT shareStopped();
    }

    void CShareService::handleConnection() {
        while (mServer != nullptr && mServer->hasPendingConnections()) {
            QTcpSocket* socket = mServer->nextPendingConnection();
            auto        state  = std::make_shared<SClientState>();
            mClients.insert(socket, state);
            QObject::connect(socket, &QTcpSocket::readyRead, this, [this, socket]() { onClientData(socket); });
            QObject::connect(socket, &QTcpSocket::disconnected, this, [this, socket]() {
                mClients.remove(socket);
                socket->deleteLater();
            });
        }
    }

    void CShareService::onClientData(QTcpSocket* socket) {
        const auto it = mClients.find(socket);
        if (it == mClients.end())
            return;
        auto& state = *it.value();
        if (state.handled)
            return;

        state.buffer.append(socket->read(kMaxHeaderBytes - state.buffer.size() + 1));
        const qsizetype headerEnd = state.buffer.indexOf("\r\n\r\n");
        if (headerEnd < 0) {
            if (state.buffer.size() > kMaxHeaderBytes) {
                state.handled = true;
                writeErrorAndClose(socket, "431 Request Header Fields Too Large", "Request headers too large");
            }
            return;
        }
        if (headerEnd > kMaxHeaderBytes) {
            state.handled = true;
            writeErrorAndClose(socket, "431 Request Header Fields Too Large", "Request headers too large");
            return;
        }

        state.handled = true;
        QObject::disconnect(socket, &QTcpSocket::readyRead, this, nullptr);
        processRequest(socket, state);
    }

    void CShareService::processRequest(QTcpSocket* socket, SClientState& state) {
        const qsizetype   headerEnd = state.buffer.indexOf("\r\n\r\n");
        const std::string raw(state.buffer.constData(), static_cast<std::size_t>(headerEnd));
        state.buffer.clear();

        // Parse request line + headers.
        const std::size_t      lineEnd = raw.find("\r\n");
        const std::string_view reqLine = (lineEnd == std::string::npos) ? std::string_view(raw) : std::string_view(raw).substr(0, lineEnd);
        const std::size_t      sp1     = reqLine.find(' ');
        const std::size_t      sp2     = (sp1 == std::string_view::npos) ? std::string_view::npos : reqLine.find(' ', sp1 + 1);
        if (sp1 == std::string_view::npos || sp2 == std::string_view::npos) {
            writeErrorAndClose(socket, "400 Bad Request", "Malformed request");
            return;
        }
        const std::string_view method  = reqLine.substr(0, sp1);
        const std::string_view version = reqLine.substr(sp2 + 1);
        if (!version.starts_with("HTTP/1.")) {
            writeErrorAndClose(socket, "400 Bad Request", "Unsupported HTTP version");
            return;
        }
        if (method != "GET" && method != "HEAD") {
            writeErrorAndClose(socket, "405 Method Not Allowed", "Method not allowed", "Allow: GET, HEAD\r\n");
            return;
        }

        std::map<std::string, std::string> headers;
        if (lineEnd != std::string::npos) {
            std::size_t pos = lineEnd + 2;
            while (pos < raw.size()) {
                std::size_t next = raw.find("\r\n", pos);
                if (next == std::string::npos)
                    next = raw.size();
                const std::string_view line  = std::string_view(raw).substr(pos, next - pos);
                const std::size_t      colon = line.find(':');
                if (colon != std::string_view::npos) {
                    const std::string key = toLowerAscii(trimAscii(line.substr(0, colon)));
                    const std::string val(trimAscii(line.substr(colon + 1)));
                    headers[key] = val;
                }
                pos = next + 2;
            }
        }

        // Sliding 60-second rate limit window.
        const auto now    = std::chrono::steady_clock::now();
        const auto cutoff = now - std::chrono::seconds(60);
        while (!mRequestTimes.empty() && mRequestTimes.front() < cutoff)
            mRequestTimes.pop_front();
        if (mConfig.maxRequestsPerMinute > 0 && mRequestTimes.size() >= mConfig.maxRequestsPerMinute) {
            writeErrorAndClose(socket, "429 Too Many Requests", "Rate limit exceeded", "Retry-After: 60\r\n");
            return;
        }
        mRequestTimes.push_back(now);

        // Constant-time password validation.
        if (!mConfig.password.empty()) {
            const auto pwIt = headers.find("x-loaf-password");
            if (pwIt == headers.end() || !constantTimeEqual(pwIt->second, mConfig.password)) {
                writeErrorAndClose(socket, "401 Unauthorized", "Password required", "WWW-Authenticate: X-Loaf-Password\r\n");
                return;
            }
        }

        // Open with O_NOFOLLOW and verify S_ISREG to prevent symlink/FIFO hangs.
        CScopedFd fd(::open(mConfig.targetPath.c_str(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC));
        if (!fd.isValid()) {
            writeErrorAndClose(socket, "404 Not Found", "Not found");
            return;
        }
        struct stat st{};
        if (::fstat(fd.get(), &st) != 0 || !S_ISREG(st.st_mode)) {
            writeErrorAndClose(socket, "403 Forbidden", "Target is not a regular file");
            return;
        }

        const std::string rawFname   = mConfig.targetPath.filename().string();
        const std::string safeFname  = sanitizeDispositionFilename(rawFname);
        const std::string rfc5987    = percentEncodeRfc5987(rawFname.empty() ? std::string_view("download") : std::string_view(rawFname));
        const std::string headerResp = std::format("HTTP/1.1 200 OK\r\n"
                                                   "Content-Type: application/octet-stream\r\n"
                                                   "Content-Disposition: attachment; filename=\"{}\"; filename*=UTF-8''{}\r\n"
                                                   "Content-Length: {}\r\n"
                                                   "X-Content-Type-Options: nosniff\r\n"
                                                   "{}"
                                                   "Connection: close\r\n\r\n",
                                                   safeFname, rfc5987, static_cast<std::uint64_t>(st.st_size), kAgplSourceHeader);
        socket->write(headerResp.data(), static_cast<qint64>(headerResp.size()));
        if (method == "HEAD" || st.st_size == 0) {
            socket->disconnectFromHost();
            return;
        }

        state.fileFd     = std::move(fd);
        auto sharedState = mClients.value(socket);
        QObject::connect(socket, &QTcpSocket::bytesWritten, this, [this, socket, sharedState](qint64) { pumpFileChunk(socket, sharedState); });
        pumpFileChunk(socket, sharedState);
    }

    void CShareService::pumpFileChunk(QTcpSocket* socket, const std::shared_ptr<SClientState>& state) {
        if (!state || state->eof || !state->fileFd.isValid())
            return;
        if (socket->state() != QAbstractSocket::ConnectedState) {
            state->fileFd.reset();
            state->eof = true;
            return;
        }

        std::array<char, kStreamChunkBytes> buf{};
        while (socket->bytesToWrite() < kHighWaterBufferBytes) {
            const ssize_t n = ::read(state->fileFd.get(), buf.data(), buf.size());
            if (n > 0) {
                socket->write(buf.data(), static_cast<qint64>(n));
                continue;
            }
            if (n < 0 && errno == EINTR)
                continue;
            state->fileFd.reset();
            state->eof = true;
            socket->disconnectFromHost();
            return;
        }
    }

} // namespace loaf
