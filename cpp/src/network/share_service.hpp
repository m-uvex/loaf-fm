#pragma once

#include "../core/error.hpp"

#include "qhash.h"
#include "qobject.h"
#include "qstring.h"
#include "qvariant.h"

#include <chrono>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <memory>
#include <string>
#include <string_view>

class QProcess;
class QTcpServer;
class QTcpSocket;
class QTimer;

namespace loaf {

    struct SShareConfig {
        std::filesystem::path targetPath;
        std::string           password;
        std::uint64_t         expirySeconds        = 3600;
        std::uint64_t         maxRequestsPerMinute = 60;
        bool                  useCloudflared       = false;
    };

    struct SQrMatrix {
        int         size = 0;
        std::string bits;
    };

    // P2P file HTTP share server using QTcpServer + optional cloudflared tunnel + libqrencode.
    // Ownership: Qt parent-child (parented to CLoafCore or caller QObject).
    class CShareService : public QObject {
        Q_OBJECT
      public:
        explicit CShareService(QObject* parent = nullptr);
        ~CShareService() override;

        [[nodiscard]] TResult<QString> startShare(const SShareConfig& config);
        void                           stopShare();
        [[nodiscard]] bool             isActive() const;
        [[nodiscard]] QString          shareUrl() const {
            return mShareUrl;
        }
        [[nodiscard]] QString lanUrl() const {
            return mLanUrl;
        }
        [[nodiscard]] QString tunnelUrl() const {
            return mTunnelUrl;
        }

        [[nodiscard]] static SQrMatrix   encodeQr(std::string_view text);
        [[nodiscard]] static QVariantMap encodeQrVariant(const QString& text);
        [[nodiscard]] static QString     localLanAddress();
        [[nodiscard]] static bool        constantTimeEqual(std::string_view a, std::string_view b);
        [[nodiscard]] static std::string sanitizeDispositionFilename(std::string_view rawName);

      Q_SIGNALS:
        void shareUrlChanged(const QString& url);
        void shareStopped();

      private:
        struct SClientState;

        void                                              handleConnection();
        void                                              onClientData(QTcpSocket* socket);
        void                                              processRequest(QTcpSocket* socket, SClientState& state);
        void                                              pumpFileChunk(QTcpSocket* socket, const std::shared_ptr<SClientState>& state);

        QTcpServer*                                       mServer      = nullptr;
        QProcess*                                         mTunnel      = nullptr;
        QTimer*                                           mExpiryTimer = nullptr;
        SShareConfig                                      mConfig;
        QString                                           mShareUrl;
        QString                                           mLanUrl;
        QString                                           mTunnelUrl;
        QString                                           mTunnelStderr;
        std::deque<std::chrono::steady_clock::time_point> mRequestTimes;
        QHash<QTcpSocket*, std::shared_ptr<SClientState>> mClients;
    };

} // namespace loaf
