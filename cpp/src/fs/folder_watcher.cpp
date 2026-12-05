#include "folder_watcher.hpp"

#include "qloggingcategory.h"
#include "qsocketnotifier.h"
#include "qtimer.h"

#include <array>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <string_view>
#include <sys/inotify.h>
#include <system_error>
#include <unistd.h>

namespace loaf {

    namespace {

        Q_LOGGING_CATEGORY(lcWatcher, "loaf.watcher")

        constexpr std::uint32_t kDirMask = IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_CLOSE_WRITE | IN_ATTRIB | IN_DELETE_SELF | IN_MOVE_SELF;

        struct SDrainResult {
            bool relevant = false;
            bool ignored  = false;
        };

        SDrainResult drainInotifyForWd(int fd, int expectedWd, std::string_view filterFilename) {
            SDrainResult                res;
            std::array<std::byte, 8192> buf{};
            for (;;) {
                const ssize_t n = ::read(fd, buf.data(), buf.size());
                if (n <= 0)
                    break;
                std::size_t off = 0;
                while (off + sizeof(inotify_event) <= static_cast<std::size_t>(n)) {
                    inotify_event ev{};
                    std::memcpy(&ev, buf.data() + off, sizeof(inotify_event));
                    const std::size_t eventEnd = off + sizeof(inotify_event) + ev.len;
                    if (eventEnd > static_cast<std::size_t>(n))
                        break;
                    if ((ev.mask & IN_Q_OVERFLOW) != 0U) {
                        res.relevant = true;
                    } else if (ev.wd == expectedWd) {
                        if ((ev.mask & IN_IGNORED) != 0U) {
                            res.ignored = true;
                        } else if (filterFilename.empty() || (ev.mask & (IN_DELETE_SELF | IN_MOVE_SELF)) != 0U) {
                            res.relevant = true;
                        } else if (ev.len > 0U) {
                            const char*            rawName = reinterpret_cast<const char*>(buf.data() + off + sizeof(inotify_event));
                            const std::string_view nameView(rawName, ::strnlen(rawName, ev.len));
                            if (nameView == filterFilename)
                                res.relevant = true;
                        }
                    }
                    off = eventEnd;
                }
            }
            return res;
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
        } else {
            qCWarning(lcWatcher) << "inotify_init1 failed:" << QString::fromStdString(std::generic_category().message(errno));
        }
    }

    CFolderWatcher::~CFolderWatcher() {
        unwatch();
        // Destroy QSocketNotifier BEFORE mInotifyFd closes so epoll_ctl(DEL) runs on a live fd.
        delete mNotifier;
        mNotifier = nullptr;
    }

    void CFolderWatcher::watch(const std::filesystem::path& dir, std::string filterFilename) {
        unwatch();
        if (!mInotifyFd.isValid())
            return;
        mFilterFilename  = std::move(filterFilename);
        mWatchDescriptor = ::inotify_add_watch(mInotifyFd.get(), dir.c_str(), kDirMask);
        if (mWatchDescriptor < 0)
            qCWarning(lcWatcher) << "inotify_add_watch failed for" << QString::fromStdString(dir.string()) << ":" << QString::fromStdString(std::generic_category().message(errno));
    }

    void CFolderWatcher::unwatch() {
        mDirty = false;
        mFilterFilename.clear();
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
        if (!mInotifyFd.isValid())
            return;
        const SDrainResult res = drainInotifyForWd(mInotifyFd.get(), mWatchDescriptor, mFilterFilename);
        if (res.ignored)
            mWatchDescriptor = -1;
        if (!res.relevant)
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
        if (!forceOverdue && mLastFire.isValid() && mLastFire.elapsed() < mMinIntervalMs) {
            const int remaining = static_cast<int>(mMinIntervalMs - mLastFire.elapsed());
            mQuietTimer->start(remaining > 10 ? remaining : 10);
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

    CDeviceWatcher::~CDeviceWatcher() {
        // Destroy notifiers BEFORE CScopedFd members close their file descriptors.
        delete mInotifyNotifier;
        mInotifyNotifier = nullptr;
        delete mMountNotifier;
        mMountNotifier = nullptr;
    }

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
