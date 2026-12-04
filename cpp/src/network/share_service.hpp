#pragma once

#include "../core/error.hpp"

#include "qobject.h"
#include "qstring.h"
#include "qvariant.h"

#include <cstdint>
#include <filesystem>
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

    // P2P file/folder HTTP share server using QTcpServer + optional cloudflared tunnel + libqrencode.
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

        [[nodiscard]] static SQrMatrix   encodeQr(std::string_view text);
        [[nodiscard]] static QVariantMap encodeQrVariant(const QString& text);
        [[nodiscard]] static QString     localLanAddress();

      Q_SIGNALS:
        void shareUrlChanged(const QString& url);
        void shareStopped();

      private:
        void          handleConnection();
        void          serveSocket(QTcpSocket* socket);

        QTcpServer*   mServer      = nullptr;
        QProcess*     mTunnel      = nullptr;
        QTimer*       mExpiryTimer = nullptr;
        SShareConfig  mConfig;
        QString       mShareUrl;
        std::uint64_t mRequestCount = 0;
    };

} // namespace loaf
