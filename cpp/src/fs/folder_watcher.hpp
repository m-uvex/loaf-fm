#pragma once

#include "../core/util.hpp"

#include "qelapsedtimer.h"
#include "qobject.h"
#include "qstring.h"

#include <cstdint>
#include <filesystem>
#include <string>

class QSocketNotifier;
class QTimer;

namespace loaf {

    // Ownership: Qt parent-child (typically owned by CFilePaneModel).
    class CFolderWatcher : public QObject {
        Q_OBJECT

      public:
        explicit CFolderWatcher(QObject* parent = nullptr);
        ~CFolderWatcher() override;

        void              watch(const std::filesystem::path& dir, std::string filterFilename = {});
        void              unwatch();
        void              setMinIntervalMs(std::int64_t intervalMs);
        [[nodiscard]] int inotifyFd() const {
            return mInotifyFd.get();
        }
        [[nodiscard]] int watchDescriptor() const {
            return mWatchDescriptor;
        }

      signals:
        void directoryChanged();

      private slots:
        void onInotifyReadable();
        void onCoalesceTimeout();

      private:
        void             fireIfReady(bool forceOverdue);

        CScopedFd        mInotifyFd;
        int              mWatchDescriptor = -1;
        std::string      mFilterFilename;
        std::int64_t     mMinIntervalMs = 250;
        bool             mDirty         = false;
        QElapsedTimer    mLastFire;
        QSocketNotifier* mNotifier     = nullptr;
        QTimer*          mQuietTimer   = nullptr;
        QTimer*          mOverdueTimer = nullptr;
    };

    // Ownership: Qt parent-child (typically owned by CDriveManager / CLoafCore).
    class CDeviceWatcher : public QObject {
        Q_OBJECT

      public:
        explicit CDeviceWatcher(QObject* parent = nullptr);
        ~CDeviceWatcher() override;

      signals:
        void devicesChanged();

      private slots:
        void onInotifyReadable();
        void onMountInfoChanged();

      private:
        CScopedFd        mInotifyFd;
        CScopedFd        mMountInfoFd;
        QSocketNotifier* mInotifyNotifier = nullptr;
        QSocketNotifier* mMountNotifier   = nullptr;
        QTimer*          mDebounceTimer   = nullptr;
    };

} // namespace loaf
