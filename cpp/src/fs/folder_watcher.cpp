#include "folder_watcher.hpp"

#include "qsocketnotifier.h"
#include "qtimer.h"

#include <array>
#include <cstring>
#include <fcntl.h>
#include <sys/inotify.h>
#include <unistd.h>

namespace loaf {

    namespace {

        constexpr std::uint32_t kDirMask = IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_CLOSE_WRITE | IN_ATTRIB | IN_DELETE_SELF | IN_MOVE_SELF;

        bool                    drainInotifyForWd(int fd, int expectedWd) {
            bool                        relevant = false;
            std::array<std::byte, 8192> buf{};
            for (;;) {
                const ssize_t n = ::read(fd, buf.data(), buf.size());
                if (n <= 0)
                    break;
                std::size_t off = 0;
                while (off + sizeof(inotify_event) <= static_cast<std::size_t>(n)) {
                    inotify_event ev{};
                    std::memcpy(&ev, buf.data() + off, sizeof(inotify_event));
                    if (ev.wd == expectedWd && (ev.mask & IN_IGNORED) == 0)
                        relevant = true;
                    off += sizeof(inotify_event) + ev.len;
                }
            }
            return relevant;
        }

        void drainFd(int fd) {
            std::array<std::byte, 8192> buf{};
            while (::read(fd, buf.data(), buf.size()) > 0) {}
        }

    } // namespace

    CFolderWatcher::CFolderWatcher(QObject* parent) : QObject(parent), mInotifyFd(::inotify_init1(IN_NONBLOCK | IN_CLOEXEC)) {
        mQuietTimer = new QTimer(this);
        mQuietTimer->setSingleShot(true);
        mQuietTimer->setInterval(120);
        connect(mQuietTimer, &QTimer::timeout, this, &CFolderWatcher::onCoalesceTimeout);

        mOverdueTimer = new QTimer(this);
        mOverdueTimer->setSingleShot(true);
        mOverdueTimer->setInterval(800);
        connect(mOverdueTimer, &QTimer::timeout, this, [this]() { fireIfReady(true); });

        if (mInotifyFd.isValid()) {
            mNotifier = new QSocketNotifier(mInotifyFd.get(), QSocketNotifier::Read, this);
            connect(mNotifier, &QSocketNotifier::activated, this, &CFolderWatcher::onInotifyReadable);
        }
    }

    CFolderWatcher::~CFolderWatcher() {
        unwatch();
    }

    void CFolderWatcher::watch(const std::filesystem::path& dir) {
        unwatch();
        if (!mInotifyFd.isValid())
            return;
        mWatchDescriptor = ::inotify_add_watch(mInotifyFd.get(), dir.c_str(), kDirMask);
    }

    void CFolderWatcher::unwatch() {
        mDirty = false;
        mQuietTimer->stop();
        mOverdueTimer->stop();
        if (mInotifyFd.isValid() && mWatchDescriptor >= 0) {
            ::inotify_rm_watch(mInotifyFd.get(), mWatchDescriptor);
            mWatchDescriptor = -1;
            drainFd(mInotifyFd.get());
        }
    }

    void CFolderWatcher::setMinIntervalMs(std::int64_t intervalMs) {
        mMinIntervalMs = intervalMs;
    }

    void CFolderWatcher::onInotifyReadable() {
        if (!mInotifyFd.isValid() || mWatchDescriptor < 0)
            return;
        if (!drainInotifyForWd(mInotifyFd.get(), mWatchDescriptor))
            return;
        mDirty = true;
        mQuietTimer->start(120);
        if (!mOverdueTimer->isActive())
            mOverdueTimer->start(800);
    }

    void CFolderWatcher::onCoalesceTimeout() {
        fireIfReady(false);
    }

    void CFolderWatcher::fireIfReady(bool forceOverdue) {
        if (!mDirty)
            return;
        if (mLastFire.isValid() && mLastFire.elapsed() < mMinIntervalMs) {
            const int remaining = static_cast<int>(mMinIntervalMs - mLastFire.elapsed());
            mQuietTimer->start(remaining > 10 ? remaining : 10);
            if (!forceOverdue)
                return;
            return;
        }
        mDirty = false;
        mQuietTimer->stop();
        mOverdueTimer->stop();
        mLastFire.restart();
        emit directoryChanged();
    }

    CDeviceWatcher::CDeviceWatcher(QObject* parent) :
        QObject(parent), mInotifyFd(::inotify_init1(IN_NONBLOCK | IN_CLOEXEC)), mMountInfoFd(::open("/proc/self/mountinfo", O_RDONLY | O_CLOEXEC)) {
        mDebounceTimer = new QTimer(this);
        mDebounceTimer->setSingleShot(true);
        mDebounceTimer->setInterval(400);
        connect(mDebounceTimer, &QTimer::timeout, this, &CDeviceWatcher::devicesChanged);

        if (mInotifyFd.isValid()) {
            for (const char* dir : {"/dev/disk/by-uuid", "/dev/disk/by-id", "/dev"}) {
                if (::inotify_add_watch(mInotifyFd.get(), dir, IN_CREATE | IN_DELETE | IN_ONLYDIR) >= 0)
                    break;
            }
            mInotifyNotifier = new QSocketNotifier(mInotifyFd.get(), QSocketNotifier::Read, this);
            connect(mInotifyNotifier, &QSocketNotifier::activated, this, &CDeviceWatcher::onInotifyReadable);
        }

        if (mMountInfoFd.isValid()) {
            mMountNotifier = new QSocketNotifier(mMountInfoFd.get(), QSocketNotifier::Exception, this);
            connect(mMountNotifier, &QSocketNotifier::activated, this, &CDeviceWatcher::onMountInfoChanged);
        }
    }

    CDeviceWatcher::~CDeviceWatcher() = default;

    void CDeviceWatcher::onInotifyReadable() {
        if (!mInotifyFd.isValid())
            return;
        drainFd(mInotifyFd.get());
        mDebounceTimer->start();
    }

    void CDeviceWatcher::onMountInfoChanged() {
        if (!mMountInfoFd.isValid())
            return;
        ::lseek(mMountInfoFd.get(), 0, SEEK_SET);
        drainFd(mMountInfoFd.get());
        mDebounceTimer->start();
    }

} // namespace loaf
