#include "../src/core/startup.hpp"

#include "../src/core/util.hpp"

#include "qtemporarydir.h"
#include "qtest.h"

#include <cstring>
#include <sys/socket.h>
#include <sys/un.h>

namespace loaf {

    namespace {

        CScopedFd bindUnixListener(const std::filesystem::path& path) {
            CScopedFd fd(::socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0));
            if (!fd.isValid())
                return {};
            sockaddr_un addr{};
            addr.sun_family           = AF_UNIX;
            const std::string pathStr = path.string();
            if (pathStr.size() >= sizeof(addr.sun_path))
                return {};
            std::memcpy(addr.sun_path, pathStr.c_str(), pathStr.size() + 1);
            if (::bind(fd.get(), reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) != 0)
                return {};
            if (::listen(fd.get(), 4) != 0)
                return {};
            return fd;
        }

    } // namespace

    class CApplicationStartupTest : public QObject {
        Q_OBJECT

      private slots:
        void environmentWinsOverStoredSetting() {
            QCOMPARE(resolveLanguage("id", "de"), std::string("id"));
        }

        void storedSettingUsedWithoutEnvironment() {
            QCOMPARE(resolveLanguage(std::nullopt, "id_ID"), std::string("id_ID"));
            QCOMPARE(resolveLanguage("", "de"), std::string("de"));
        }

        void emptyMeansSystemDefault() {
            QCOMPARE(resolveLanguage(std::nullopt, std::nullopt), std::string(""));
            QCOMPARE(resolveLanguage("  ", "   "), std::string(""));
        }

        void recoversFromStaleWaylandAndDisplaySockets() {
            QTemporaryDir runtimeDir;
            QTemporaryDir x11Dir;
            QVERIFY(runtimeDir.isValid());
            QVERIFY(x11Dir.isValid());
            const std::filesystem::path rt(runtimeDir.path().toStdString());
            const std::filesystem::path x11(x11Dir.path().toStdString());

            const auto                  liveWl = bindUnixListener(rt / "wayland-1");
            QVERIFY(liveWl.isValid());
            {
                const auto staleWl = bindUnixListener(rt / "wayland-2");
                QVERIFY(staleWl.isValid());
            }
            QVERIFY(writeAtomic(rt / "wayland-1.lock", std::string_view{""}).has_value());
            QVERIFY(writeAtomic(rt / "wayland-0.lock", std::string_view{""}).has_value());

            const auto liveX0 = bindUnixListener(x11 / "X0");
            QVERIFY(liveX0.isValid());
            {
                const auto staleX1 = bindUnixListener(x11 / "X1");
                QVERIFY(staleX1.isValid());
            }

            const SDisplayEnv      env{"wayland-2", ":1", "wayland", rt};
            const SDisplayEnvPatch patch = resolveDisplayEnv(env, x11);
            QCOMPARE(patch, (SDisplayEnvPatch{"wayland-1", ":0", std::nullopt}));
        }

        void preservesConfiguredLiveWaylandSocket() {
            QTemporaryDir runtimeDir;
            QTemporaryDir x11Dir;
            QVERIFY(runtimeDir.isValid());
            QVERIFY(x11Dir.isValid());
            const std::filesystem::path rt(runtimeDir.path().toStdString());
            const std::filesystem::path x11(x11Dir.path().toStdString());

            const auto                  wl1 = bindUnixListener(rt / "wayland-1");
            const auto                  wl2 = bindUnixListener(rt / "wayland-2");
            QVERIFY(wl1.isValid() && wl2.isValid());

            const SDisplayEnv      env{"wayland-2", std::nullopt, "wayland", rt};
            const SDisplayEnvPatch patch = resolveDisplayEnv(env, x11);
            QCOMPARE(patch, SDisplayEnvPatch{});
        }

        void discoversWaylandSocketWhenUnset() {
            QTemporaryDir runtimeDir;
            QTemporaryDir x11Dir;
            QVERIFY(runtimeDir.isValid());
            QVERIFY(x11Dir.isValid());
            const std::filesystem::path rt(runtimeDir.path().toStdString());
            const std::filesystem::path x11(x11Dir.path().toStdString());

            const auto                  wl1 = bindUnixListener(rt / "wayland-1");
            QVERIFY(wl1.isValid());

            const SDisplayEnv      env{std::nullopt, std::nullopt, std::nullopt, rt};
            const SDisplayEnvPatch patch = resolveDisplayEnv(env, x11);
            QCOMPARE(patch, (SDisplayEnvPatch{"wayland-1", std::nullopt, std::nullopt}));
        }

        void fallsBackToXcbWhenOnlyX11IsLive() {
            QTemporaryDir runtimeDir;
            QTemporaryDir x11Dir;
            QVERIFY(runtimeDir.isValid());
            QVERIFY(x11Dir.isValid());
            const std::filesystem::path rt(runtimeDir.path().toStdString());
            const std::filesystem::path x11(x11Dir.path().toStdString());

            {
                const auto staleWl = bindUnixListener(rt / "wayland-2");
                QVERIFY(staleWl.isValid());
            }
            const auto liveX0 = bindUnixListener(x11 / "X0");
            QVERIFY(liveX0.isValid());

            const SDisplayEnv      env{"wayland-2", ":1", "wayland", rt};
            const SDisplayEnvPatch patch = resolveDisplayEnv(env, x11);
            QCOMPARE(patch, (SDisplayEnvPatch{std::nullopt, ":0", "xcb"}));
        }

        void ignoresHeadlessQpaPlatforms() {
            QTemporaryDir runtimeDir;
            QTemporaryDir x11Dir;
            QVERIFY(runtimeDir.isValid());
            QVERIFY(x11Dir.isValid());
            const std::filesystem::path rt(runtimeDir.path().toStdString());
            const std::filesystem::path x11(x11Dir.path().toStdString());

            const auto                  liveWl = bindUnixListener(rt / "wayland-1");
            QVERIFY(liveWl.isValid());

            const SDisplayEnv      env{"wayland-9", ":9", "offscreen", rt};
            const SDisplayEnvPatch patch = resolveDisplayEnv(env, x11);
            QCOMPARE(patch, SDisplayEnvPatch{});
        }
    };

} // namespace loaf

QTEST_GUILESS_MAIN(loaf::CApplicationStartupTest)
#include "test_application_startup.moc"
