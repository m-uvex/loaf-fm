#include "core/settings_store.hpp"
#include "core/startup.hpp"
#include "desktop/native_bridge.hpp"
#include "desktop/thumbnail_provider.hpp"

#include "qguiapplication.h"
#include "qloggingcategory.h"
#include "qqmlapplicationengine.h"
#include "qtimer.h"
#include "qurl.h"

#include <cstdlib>
#include <print>
#include <string_view>
#include <vector>

int main(int argc, char* argv[]) {
    std::vector<std::string_view> rawArgs;
    rawArgs.reserve(argc > 1 ? static_cast<std::size_t>(argc - 1) : 0);
    for (int i = 1; i < argc; ++i)
        rawArgs.emplace_back(argv[i]);

    const auto parsed = loaf::parseCliArgs(rawArgs);
    if (!parsed.has_value()) {
        std::println(stderr, "loaf: {}", parsed.error().message);
        return 2;
    }

    const loaf::SCliArgs& cli = parsed.value();
    if (cli.showHelp) {
        std::print("{}", loaf::helpText());
        return 0;
    }
    if (cli.showVer) {
        std::println("loaf {}", LOAF_VERSION);
        return 0;
    }
    if (cli.verbose)
        ::setenv("LOAF_VERBOSE", "1", 1);
    else
        QLoggingCategory::setFilterRules(QStringLiteral("qt.qpa.wayland.textinput.warning=false"));

    const bool admin = loaf::CSettingsStore::isEffectiveRoot();
    loaf::CNativeBridge::setApplicationIdentity(QStringLiteral(LOAF_VERSION), QString::fromStdString(cli.windowClass));

    const auto        envLang = loaf::envLanguage();
    const auto        stored  = loaf::CSettingsStore::get("language");
    const std::string language =
        loaf::resolveLanguage(envLang ? std::optional<std::string_view>(*envLang) : std::nullopt, stored ? std::optional<std::string_view>(*stored) : std::nullopt);
    loaf::CNativeBridge::setApplicationLanguage(QString::fromStdString(language));
    loaf::sanitizeDisplayEnv();

    QGuiApplication app(argc, argv);

    const bool      openNewWindow = loaf::CSettingsStore::getBool("openInNewWindow", true);
    const bool      skipForward   = cli.newWindow || admin || cli.windowClass != loaf::kDefaultWindowClass || (openNewWindow && !cli.portal);
    const bool      noDbusService = cli.newWindow || admin || cli.windowClass != loaf::kDefaultWindowClass;

    QStringList     qPaths;
    qPaths.reserve(static_cast<qsizetype>(cli.paths.size()));
    for (const auto& p : cli.paths)
        qPaths.append(QString::fromStdString(p));

    if (!skipForward) {
        QStringList forwardPaths;
        QString     forwardMode;
        if (cli.portal) {
            forwardMode = QStringLiteral("portal");
        } else if (qPaths.isEmpty()) {
            forwardMode = QStringLiteral("window");
        } else {
            forwardPaths = qPaths;
            forwardMode  = QStringLiteral("tab");
        }
        if (loaf::CNativeBridge::forwardToRunningInstance(forwardPaths, forwardMode))
            return 0;
    }

    QQmlApplicationEngine engine;
    engine.addImageProvider(QStringLiteral("thumb"), new loaf::CThumbnailProvider());
    QStringList modes;
    modes << (cli.mini ? QStringLiteral("mini") : QStringLiteral("tab"));
    if (noDbusService)
        modes << QStringLiteral("new-window");
    if (cli.portal)
        modes << QStringLiteral("portal");
    loaf::CNativeBridge::instance()->configureStartup(qPaths, modes.join(QLatin1Char(',')), &engine);

    QObject::connect(
        &engine, &QQmlApplicationEngine::objectCreationFailed, &app,
        []() {
            std::println(stderr, "Failed to load Loaf QML application");
            QCoreApplication::exit(1);
        },
        Qt::QueuedConnection);

    const QString envQml = qEnvironmentVariable("LOAF_QML");
    const QUrl    url    = envQml.isEmpty() ? QUrl(QStringLiteral("qrc:/qt/qml/Loaf/qml/main.qml")) : QUrl::fromLocalFile(envQml);
    engine.load(url);

    if (qEnvironmentVariableIsSet("LOAF_AUTOCLOSE"))
        QTimer::singleShot(250, &app, &QCoreApplication::quit);

    return app.exec();
}
