#include "loaf/native.h"
#include "loaf/portal.h"
#include "loaf/sharetray.h"
#include "loaf/thumbnails.h"
#include "loaf/highlighter.h"
#include "loaf/annotations.h"
#include "m3shapes/material_shape.h"
#include "m3shapes/morph.h"
#include "m3shapes/shapes.h"

#include <fcntl.h>
#include <cmath>
#include <memory>
#include <string_view>
#include <unistd.h>
#include <qqml.h>

#ifdef __GLIBC__
#include <malloc.h>
#endif

#include <QClipboard>
#include <QCoreApplication>
#include <QCryptographicHash>
#include <QDBusArgument>
#include <QFontDatabase>
#include <QPointer>
#include <thread>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusInterface>
#include <QDBusReply>
#include <QDBusMessage>
#include <QDBusVariant>
#include <QDBusPendingReply>
#include <QDBusPendingCallWatcher>
#include <QDBusUnixFileDescriptor>
#include <QDir>
#include <QDropEvent>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QGuiApplication>
#include <QImage>
#include <QImageReader>
#include <QPainter>
#include <QPixmapCache>
#include <QQuickImageProvider>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>
#include <QLocale>
#include <QMimeData>
#include <QMimeDatabase>
#include <QMutex>
#include <QMutexLocker>
#include <QPointer>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickWindow>
#include <QSGRendererInterface>
#include <QQuickItem>
#include <QFont>
#include <QFontDatabase>
#include <QFontMetricsF>
#include <QTextLayout>
#include <QTextOption>
#include <QWheelEvent>
#include <QPointingDevice>
#include <QInputDevice>
#include <QKeyEvent>
#include <QDateTime>
#include <QStyleHints>
#include <QTimer>
#include <QTranslator>
#include <QStandardPaths>
#include <QUrl>
#include <QVariantAnimation>
#include <QEasingCurve>
#include <QAbstractItemModel>
#include <algorithm>
#include <optional>

namespace loaf {

namespace {

constexpr qsizetype kMaxElideExtensionLength = 16;

qsizetype extensionStartIndex(QStringView name, bool isDir) noexcept
{
    if (isDir || name.isEmpty())
        return -1;
    const qsizetype slash = name.lastIndexOf(QLatin1Char('/'));
    const qsizetype baseStart = slash + 1;
    const qsizetype dot = name.lastIndexOf(QLatin1Char('.'));
    if (dot <= baseStart || dot + 1 >= name.size())
        return -1;

    const QStringView extPart = name.sliced(dot + 1);
    if (extPart.size() > kMaxElideExtensionLength)
        return -1;
    for (const QChar ch : extPart) {
        if (ch.isSpace())
            return -1;
    }

    // Preserve compound .tar.<ext> archive extensions when a non-empty stem precedes .tar.
    if (dot - baseStart > 4
        && name.sliced(dot - 4, 4).compare(QLatin1String(".tar"), Qt::CaseInsensitive) == 0) {
        const qsizetype tarDot = dot - 4;
        if (tarDot > baseStart && (name.size() - tarDot - 1) <= kMaxElideExtensionLength)
            return tarDot;
    }
    return dot;
}

std::optional<qsizetype> overflowLastLineStart(const QString &text, const QFont &font, qreal maxWidth, int maxLines)
{
    QTextLayout layout(text, font);
    QTextOption option;
    option.setWrapMode(QTextOption::WrapAnywhere);
    layout.setTextOption(option);
    layout.beginLayout();

    qsizetype lastLineStart = 0;
    for (int i = 0; i < maxLines; ++i) {
        QTextLine line = layout.createLine();
        if (!line.isValid()) {
            layout.endLayout();
            return std::nullopt;
        }
        line.setLineWidth(maxWidth);
        lastLineStart = line.textStart();
    }
    const bool overflows = layout.createLine().isValid();
    layout.endLayout();
    return overflows ? std::optional<qsizetype>(lastLineStart) : std::nullopt;
}

QString elideLineWithExtension(const QString &text, qsizetype extStart, const QFontMetricsF &fm,
                               const QFont &font, qreal maxWidth)
{
    const QString ellipsis = QStringLiteral("\u2026");
    auto fitsOne = [&](const QString &s) {
        return !overflowLastLineStart(s, font, maxWidth, 1).has_value();
    };
    if (extStart < 0 || extStart >= text.size()) {
        QString elided = fm.elidedText(text, Qt::ElideRight, maxWidth);
        if (!fitsOne(elided))
            elided = fm.elidedText(text, Qt::ElideRight, std::max<qreal>(0.0, maxWidth - 1.0));
        return elided;
    }

    const QString stem = text.left(extStart);
    const QString ext = text.sliced(extStart);
    const qreal extWidth = fm.horizontalAdvance(ext);
    const qreal ellipsisWidth = fm.horizontalAdvance(ellipsis);
    if (extWidth + ellipsisWidth > maxWidth)
        return fm.elidedText(text, Qt::ElideRight, maxWidth);

    qreal budget = maxWidth - extWidth;
    for (int attempt = 0; attempt < 6; ++attempt) {
        QString elidedStem = fm.elidedText(stem, Qt::ElideRight, budget);
        if (elidedStem == stem && !stem.isEmpty()) {
            budget = std::max<qreal>(ellipsisWidth, fm.horizontalAdvance(stem) - 1.0);
            elidedStem = fm.elidedText(stem, Qt::ElideRight, budget);
            if (elidedStem == stem)
                elidedStem = ellipsis;
        }
        if (elidedStem.isEmpty())
            elidedStem = ellipsis;
        QString candidate = elidedStem + ext;
        if (fitsOne(candidate))
            return candidate;
        const qreal overflow = std::max<qreal>(1.0, fm.horizontalAdvance(candidate) - maxWidth);
        budget = std::min(budget - overflow, fm.horizontalAdvance(elidedStem) - 0.5);
        if (budget < ellipsisWidth)
            break;
    }

    const QString minimal = ellipsis + ext;
    if (fitsOne(minimal))
        return minimal;
    return fm.elidedText(text, Qt::ElideRight, maxWidth);
}

} // namespace

static const char *kService = "io.github.m_uvex.Loaf";
static const char *kPath = "/io/github/m_uvex/Loaf";

// Single owner of the language state: requested locale name, the installed
// translators (parented to the QCoreApplication instance), and the QML engine.
struct LanguageState {
    QString requestedLocale;
    QList<QTranslator *> translators;
    QPointer<QQmlApplicationEngine> engine;
};
static LanguageState languageState;

static QString toQString(rust::Str s)
{
    return QString::fromUtf8(s.data(), static_cast<qsizetype>(s.size()));
}

// The locale to use: the override when valid, else the system locale.
static QLocale resolvedLocale()
{
    if (!languageState.requestedLocale.isEmpty()) {
        const QLocale locale(languageState.requestedLocale);
        if (locale != QLocale::c())
            return locale;
    }
    return QLocale::system();
}

// Stores the override locale and makes the resolved locale the default.
static QLocale storeRequestedLocale(rust::Str localeName)
{
    languageState.requestedLocale = toQString(localeName);
    const QLocale locale = resolvedLocale();
    QLocale::setDefault(locale);
    return locale;
}

// Catalogues fetched at run time; must match translations::dir() in Rust.
static QString downloadedTranslationsDir()
{
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation) + QStringLiteral("/loaf/translations");
}

// Installs the translators for `locale` in place of the previous ones. Qt asks
// the newest first, so a downloaded catalogue wins and the embedded one fills
// whatever it lacks. With neither, source (English) strings render.
static void installTranslatorFor(const QLocale &locale)
{
    for (QTranslator *translator : std::as_const(languageState.translators)) {
        QCoreApplication::removeTranslator(translator);
        translator->deleteLater();
    }
    languageState.translators.clear();
    // English goes in first, so "%n item(s)" reads right even where no other
    // catalogue matches. Later translators take priority over it.
    auto *english = new QTranslator(QCoreApplication::instance());
    if (english->load(QStringLiteral(":/i18n/loaf_en_US.qm"))) {
        QCoreApplication::installTranslator(english);
        languageState.translators.append(english);
    } else {
        delete english;
    }
    for (const QString &dir : {QStringLiteral(":/i18n"), downloadedTranslationsDir()}) {
        auto *candidate = new QTranslator(QCoreApplication::instance());
        if (!candidate->load(locale, QStringLiteral("loaf"), QStringLiteral("_"), dir)) {
            delete candidate;
            continue;
        }
        QCoreApplication::installTranslator(candidate);
        languageState.translators.append(candidate);
    }
}

static rust::String toRust(const QString &s)
{
    const QByteArray utf8 = s.toUtf8();
    return rust::String(utf8.constData(), static_cast<size_t>(utf8.size()));
}

// Accepts local paths and Loaf MTP locations. MTP validation happens in Rust.
static QStringList toLocalPaths(const QStringList &items)
{
    QStringList out;
    for (const QString &item : items) {
        if (item.isEmpty())
            continue;
        if (item.startsWith(QLatin1String("mtp://"))) {
            out << item;
            continue;
        }
        const QUrl url = item.startsWith(QLatin1Char('/')) ? QUrl::fromLocalFile(item) : QUrl::fromUserInput(item);
        if (url.isLocalFile())
            out << QFileInfo(url.toLocalFile()).absoluteFilePath();
    }
    return out;
}

// The platform font the app was started with. "system" in the font chooser
// means exactly this font, so it is captured before anything calls
// setApplicationFont().
static QFont g_initialAppFont;
static bool g_initialAppFontCaptured = false;

static void captureInitialAppFont()
{
    if (g_initialAppFontCaptured || !QGuiApplication::instance())
        return;
    g_initialAppFont = QGuiApplication::font();
    g_initialAppFontCaptured = true;
}

namespace {
// power-profiles-daemon and its stand-ins, newest name first.
struct PowerProfilesService {
    const char *name;
    const char *path;
};
constexpr PowerProfilesService kPowerProfiles[] = {
    {"org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles"},
    {"net.hadess.PowerProfiles", "/net/hadess/PowerProfiles"},
};
constexpr int kPowerProfilesCount = int(sizeof(kPowerProfiles) / sizeof(kPowerProfiles[0]));
}

void LoafNative::setPowerSaver(bool on)
{
    if (m_powerSaver == on)
        return;
    m_powerSaver = on;
    Q_EMIT powerSaverChanged();
}

// Asynchronous so that activating the daemon never delays the first frame.
void LoafNative::watchPowerProfile(int service)
{
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected() || service >= kPowerProfilesCount) {
        watchPlatformProfile();
        return;
    }
    const PowerProfilesService &target = kPowerProfiles[service];
    QDBusMessage get = QDBusMessage::createMethodCall(QString::fromLatin1(target.name), QString::fromLatin1(target.path),
        QStringLiteral("org.freedesktop.DBus.Properties"), QStringLiteral("Get"));
    get << QString::fromLatin1(target.name) << QStringLiteral("ActiveProfile");
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(get, 3000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, service](QDBusPendingCallWatcher *call) {
        call->deleteLater();
        const QDBusPendingReply<QDBusVariant> reply = *call;
        if (reply.isError()) {
            watchPowerProfile(service + 1);
            return;
        }
        const PowerProfilesService &found = kPowerProfiles[service];
        m_powerService = service;
        QDBusConnection::systemBus().connect(QString::fromLatin1(found.name), QString::fromLatin1(found.path),
            QStringLiteral("org.freedesktop.DBus.Properties"), QStringLiteral("PropertiesChanged"), this,
            SLOT(onPowerProfilesChanged(QString, QVariantMap, QStringList)));
        setPowerSaver(reply.value().variant().toString() == QLatin1String("power-saver"));
    });
}

void LoafNative::onPowerProfilesChanged(const QString &interface, const QVariantMap &changed, const QStringList &)
{
    if (interface != QLatin1String(kPowerProfiles[m_powerService].name))
        return;
    const auto it = changed.constFind(QStringLiteral("ActiveProfile"));
    if (it != changed.constEnd())
        setPowerSaver(it->toString() == QLatin1String("power-saver"));
}

// Without a daemon the firmware profile is the only source, and sysfs sends
// no change events that Qt can watch, so it is read on a slow timer.
void LoafNative::watchPlatformProfile()
{
    const QString path = QStringLiteral("/sys/firmware/acpi/platform_profile");
    if (!QFile::exists(path))
        return;
    const auto read = [this, path] {
        QFile file(path);
        if (file.open(QIODevice::ReadOnly))
            setPowerSaver(file.readAll().trimmed() == "low-power");
    };
    auto *timer = new QTimer(this);
    connect(timer, &QTimer::timeout, this, read);
    timer->start(10000);
    read();
}

void LoafNative::setKeyboardNav(bool on)
{
    if (m_keyboardNav == on)
        return;
    m_keyboardNav = on;
    Q_EMIT keyboardNavChanged();
}

bool LoafNative::eventFilter(QObject *watched, QEvent *event)
{
    auto *quickWindow = qobject_cast<QQuickWindow *>(watched);
    if (!quickWindow)
        return false;
    // Track the first window's scene graph so Dev Options can name the
    // renderer once it is really in use.
    if (!m_rendererTracked && (event->type() == QEvent::Polish || event->type() == QEvent::Show)) {
        m_rendererTracked = true;
        connect(quickWindow, &QQuickWindow::sceneGraphInitialized, this, [this, quickWindow]() {
            readRenderer(quickWindow);
        });
        if (quickWindow->isSceneGraphInitialized())
            readRenderer(quickWindow);
    }
    switch (event->type()) {
    case QEvent::KeyPress:
        switch (static_cast<QKeyEvent *>(event)->key()) {
        case Qt::Key_Tab:
        case Qt::Key_Backtab:
        case Qt::Key_Up:
        case Qt::Key_Down:
        case Qt::Key_Left:
        case Qt::Key_Right:
            setKeyboardNav(true);
            break;
        default:
            break;
        }
        break;
    case QEvent::MouseButtonPress:
    case QEvent::TouchBegin:
        setKeyboardNav(false);
        break;
    case QEvent::DragEnter:
    case QEvent::DragMove:
    case QEvent::Drop: {
        auto *drop = static_cast<QDropEvent *>(event);
        // The release event may have no buttons; retain the drag's initiating button.
        if (event->type() == QEvent::DragEnter || drop->buttons() != Qt::NoButton)
            m_dropButtons = int(drop->buttons());
        m_dropModifiers = int(drop->modifiers());
        if (event->type() == QEvent::Drop) {
            QTimer::singleShot(0, this, [this]() {
                m_dropButtons = 0;
                m_dropModifiers = 0;
            });
        }
        break;
    }
    case QEvent::DragLeave:
        m_dropButtons = 0;
        m_dropModifiers = 0;
        break;
    default:
        break;
    }
    return false;
}

LoafNative::LoafNative(QObject *parent)
    : QObject(parent)
{
    watchPowerProfile(0);
    captureInitialAppFont();
    for (const char *service : {"org.kde.kmtpd5", "org.kde.kiod6", "org.kde.kiod5"}) {
        QDBusConnection::sessionBus().connect(QString::fromLatin1(service),
            QStringLiteral("/modules/kmtpd"), QStringLiteral("org.kde.kmtp.Daemon"),
            QStringLiteral("devicesChanged"), this, SLOT(notifyMtpDevicesChanged()));
    }
    if (QClipboard *cb = QGuiApplication::clipboard()) {
        // Parse once per change: reading another app's clipboard can block,
        // so menus must never do it synchronously.
        connect(cb, &QClipboard::dataChanged, this, [this] {
            m_clipboard = readClipboard();
            Q_EMIT clipboardChanged();
        });
        // Defer the first read until after the window is on screen: asking a
        // slow selection owner for its data here delays the first frame.
        QTimer::singleShot(0, this, [this] {
            m_clipboard = readClipboard();
            Q_EMIT clipboardChanged();
        });
    }
}

void LoafNative::setClipboardFiles(const QStringList &paths, bool cut)
{
    QList<QUrl> urls;
    QByteArray gnome = cut ? "cut" : "copy";
    QStringList plain;
    bool hasMtp = false;
    for (const QString &p : paths) {
        const bool mtp = p.startsWith(QLatin1String("mtp://"));
        hasMtp |= mtp;
        const QUrl u = mtp ? QUrl(p) : QUrl::fromLocalFile(p);
        urls << u;
        gnome += '\n' + u.toEncoded();
        plain << p;
    }
    auto *data = new QMimeData;
    // Loaf MTP addresses are private provider identities, not KIO URLs.
    // Keep them in our MIME format so copying between Loaf windows works.
    if (!hasMtp) {
        data->setUrls(urls);
        data->setData(QStringLiteral("x-special/gnome-copied-files"), gnome);
        data->setData(QStringLiteral("application/x-kde-cutselection"), cut ? "1" : "0");
    }
    data->setData(QStringLiteral("application/x-loaf-files"), gnome);
    data->setText(plain.join(QLatin1Char('\n')));
    QGuiApplication::clipboard()->setMimeData(data);
}

QVariantMap LoafNative::clipboardFiles() const
{
    return m_clipboard;
}

QVariantMap LoafNative::readClipboard() const
{
    QVariantMap result{{QStringLiteral("cut"), false}, {QStringLiteral("paths"), QStringList()}};
    const QMimeData *data = QGuiApplication::clipboard()->mimeData();
    if (!data)
        return result;
    bool cut = false;
    QStringList paths;
    const bool ours = data->hasFormat(QStringLiteral("application/x-loaf-files"));
    if (ours || data->hasFormat(QStringLiteral("x-special/gnome-copied-files"))) {
        const QList<QByteArray> lines = data->data(ours ? QStringLiteral("application/x-loaf-files") : QStringLiteral("x-special/gnome-copied-files")).split('\n');
        for (int i = 0; i < lines.size(); ++i) {
            const QByteArray line = lines[i].trimmed();
            if (i == 0 && (line == "cut" || line == "copy")) {
                cut = line == "cut";
                continue;
            }
            if (line.isEmpty())
                continue;
            const QUrl u = QUrl::fromEncoded(line);
            if (u.isLocalFile())
                paths << u.toLocalFile();
            else if (ours && u.scheme() == QLatin1String("mtp") && !u.host().isEmpty())
                paths << u.toString(QUrl::FullyEncoded);
        }
    }
    if (paths.isEmpty() && data->hasUrls()) {
        for (const QUrl &u : data->urls()) {
            if (u.isLocalFile())
                paths << u.toLocalFile();
        }
        cut = data->data(QStringLiteral("application/x-kde-cutselection")) == "1";
    }
    result[QStringLiteral("cut")] = cut;
    result[QStringLiteral("paths")] = paths;
    return result;
}

bool LoafNative::clipboardHasFiles() const
{
    return !clipboardFiles().value(QStringLiteral("paths")).toStringList().isEmpty();
}

void LoafNative::setClipboardText(const QString &text)
{
    QGuiApplication::clipboard()->setText(text);
}

void LoafNative::clearClipboardIfOurs()
{
    const QMimeData *data = QGuiApplication::clipboard()->mimeData();
    if (data && data->hasFormat(QStringLiteral("application/x-loaf-files")))
        QGuiApplication::clipboard()->clear();
}

QString LoafNative::mimeType(const QString &path, bool sniffContents) const
{
    static QMimeDatabase db;
    return db.mimeTypeForFile(path, sniffContents ? QMimeDatabase::MatchDefault : QMimeDatabase::MatchExtension).name();
}

QString LoafNative::mimeComment(const QString &path) const
{
    static QMimeDatabase db;
    return db.mimeTypeForFile(path).comment();
}

QStringList LoafNative::takePendingOpen()
{
    QStringList out;
    out.swap(m_pending);
    return out;
}

void LoafNative::queueOpen(const QStringList &paths, const QString &mode)
{
    m_pending = paths;
    if (!mode.isEmpty())
        m_mode = mode;
    Q_EMIT openRequested(paths, mode);
}

bool LoafNative::isAdmin() const
{
    return ::geteuid() == 0;
}

QString LoafNative::qtVersion() const
{
    return QString::fromLatin1(qVersion());
}

void LoafNative::readRenderer(QQuickWindow *window)
{
    if (!window || !window->isSceneGraphInitialized())
        return;
    QString name;
    if (auto *ri = window->rendererInterface()) {
        switch (ri->graphicsApi()) {
        case QSGRendererInterface::Software: name = QStringLiteral("Software"); break;
        case QSGRendererInterface::OpenGL: name = QStringLiteral("OpenGL"); break;
        case QSGRendererInterface::Vulkan: name = QStringLiteral("Vulkan"); break;
        case QSGRendererInterface::Metal: name = QStringLiteral("Metal"); break;
        case QSGRendererInterface::Direct3D11: name = QStringLiteral("Direct3D 11"); break;
        case QSGRendererInterface::OpenVG: name = QStringLiteral("OpenVG"); break;
        case QSGRendererInterface::Null: name = QStringLiteral("Null"); break;
        default: break;
        }
    }
    if (name.isEmpty() || name == m_renderer)
        return;
    m_renderer = name;
    Q_EMIT rendererChanged();
}

void LoafNative::respondPicker(const QString &handle, uint code, const QString &resultsJson)
{
    if (m_portal)
        m_portal->respond(handle, code, resultsJson);
}

void LoafNative::cancelPicker(const QString &handle)
{
    respondPicker(handle, 1, QStringLiteral("{}"));
}

bool LoafNative::fileExists(const QString &path) const
{
    return QFileInfo::exists(path);
}
QString LoafNative::canonicalPath(const QString &path) const
{
    return QFileInfo(path).canonicalFilePath();
}

static QTemporaryDir *terminalTempDir()
{
    static QTemporaryDir dir(QStringLiteral("/tmp/loaf-terminal-XXXXXX"));
    return dir.isValid() ? &dir : nullptr;
}

static bool writePrivateFile(const QString &path, const QByteArray &data)
{
    QSaveFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(data) == data.size() && file.commit();
}

static QString shellQuote(const QString &value)
{
    QString quoted = value;
    quoted.replace(QLatin1Char('\''), QStringLiteral("'\\''"));
    return QLatin1Char('\'') + quoted + QLatin1Char('\'');
}

// Only the generated filename enters the shell binding. Folder names are data.
QString LoafNative::terminalTarget(const QString &path) const
{
    if (isAdmin() || !path.startsWith('/') || !isDirectory(path))
        return {};
    auto *dir = terminalTempDir();
    if (!dir)
        return {};
    const QString target = dir->filePath(QStringLiteral("cwd"));
    if (!writePrivateFile(target, path.toUtf8() + '\0'))
        return {};
    return target;
}

QString LoafNative::terminalScheme(const QStringList &palette, const QColor &background,
                                   const QColor &foreground) const
{
    auto *dir = terminalTempDir();
    if (!dir || palette.size() != 16)
        return {};
    QByteArray text;
    const auto add = [&text](const QString &section, const QColor &color) {
        for (const char *suffix : {"", "Intense", "Faint"})
            text += QStringLiteral("[%1%2]\nColor=%3,%4,%5\n\n")
                        .arg(section, QLatin1String(suffix))
                        .arg(color.red())
                        .arg(color.green())
                        .arg(color.blue())
                        .toUtf8();
    };
    add(QStringLiteral("Background"), background);
    add(QStringLiteral("Foreground"), foreground);
    for (int i = 0; i < 8; ++i) {
        const QString section = QStringLiteral("Color%1").arg(i);
        const QColor normal(palette.at(i));
        const QColor intense(palette.at(i + 8));
        for (const auto &[suffix, color] : {std::pair{"", normal}, {"Intense", intense}, {"Faint", normal}})
            text += QStringLiteral("[%1%2]\nColor=%3,%4,%5\n\n")
                        .arg(section, QLatin1String(suffix))
                        .arg(color.red())
                        .arg(color.green())
                        .arg(color.blue())
                        .toUtf8();
    }
    // The widget caches schemes by name, so a new palette needs a new one.
    const QString name = QStringLiteral("loaf-%1").arg(qHash(text), 0, 16);
    text += "[General]\nDescription=" + name.toUtf8() + "\nOpacity=1\n";
    if (!writePrivateFile(dir->filePath(name + QStringLiteral(".colorscheme")), text))
        return {};
    qputenv("COLORSCHEMES_DIR", QFile::encodeName(dir->path()));
    return name;
}

QRectF LoafNative::cursorRect(QQuickItem *item) const
{
    return item ? item->inputMethodQuery(Qt::ImCursorRectangle).toRectF() : QRectF();
}

QVariantMap LoafNative::terminalLaunch(const QString &shellPath, const QString &targetFile) const
{
    if (isAdmin() || shellPath.isEmpty())
        return {};
    const QString shellName = QFileInfo(shellPath).fileName();
    QVariantMap fallback{
        {QStringLiteral("program"), shellPath},
        {QStringLiteral("args"), QStringList{}},
        {QStringLiteral("shellName"), shellName},
        {QStringLiteral("canFollow"), false},
    };
    auto *dir = terminalTempDir();
    if (!dir || targetFile.isEmpty())
        return fallback;
    const QString quotedTarget = shellQuote(targetFile);
    if (shellName == QLatin1String("fish")) {
        fallback[QStringLiteral("args")] = QStringList{
            QStringLiteral("--init-command"),
            QStringLiteral("bind \\cg\\cg 'builtin cd -- (string split0 < ") + targetFile
                + QStringLiteral("); commandline -f repaint'"),
        };
        fallback[QStringLiteral("canFollow")] = true;
    } else if (shellName == QLatin1String("bash")) {
        const QString rcPath = dir->filePath(QStringLiteral("bashrc"));
        const QByteArray script =
            "[ -r /etc/bash.bashrc ] && . /etc/bash.bashrc\n"
            "[ -r \"$HOME/.bashrc\" ] && . \"$HOME/.bashrc\"\n"
            "__loaf_cd() {\n"
            "    local d\n"
            "    IFS= read -r -d '' d < "
            + quotedTarget.toUtf8()
            + " || return\n"
              "    builtin cd -- \"$d\"\n"
              "}\n"
              "bind -x '\"\\C-g\\C-g\": __loaf_cd'\n";
        if (writePrivateFile(rcPath, script)) {
            fallback[QStringLiteral("args")] = QStringList{QStringLiteral("--rcfile"), rcPath};
            fallback[QStringLiteral("canFollow")] = true;
        }
    } else if (shellName == QLatin1String("zsh")) {
        const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
        const QString zdot = dir->filePath(QStringLiteral("zdot"));
        if (!envBin.isEmpty() && QDir().mkpath(zdot)) {
            const QByteArray zshenv =
                "_loaf_zd=\"$ZDOTDIR\"\n"
                "if [[ -n \"${_LOAF_ORIG_ZDOTDIR+x}\" ]]; then\n"
                "    ZDOTDIR=\"$_LOAF_ORIG_ZDOTDIR\"\n"
                "else\n"
                "    unset ZDOTDIR\n"
                "fi\n"
                "[[ -r \"${ZDOTDIR:-$HOME}/.zshenv\" ]] && source \"${ZDOTDIR:-$HOME}/.zshenv\"\n"
                "_LOAF_ORIG_ZDOTDIR=\"${ZDOTDIR-}\"\n"
                "_LOAF_HAD_ZDOTDIR=\"${ZDOTDIR+1}\"\n"
                "ZDOTDIR=\"$_loaf_zd\"\n"
                "unset _loaf_zd\n";
            const QByteArray zshrc =
                "if [[ -n \"$_LOAF_HAD_ZDOTDIR\" ]]; then\n"
                "    ZDOTDIR=\"$_LOAF_ORIG_ZDOTDIR\"\n"
                "else\n"
                "    unset ZDOTDIR\n"
                "fi\n"
                "unset _LOAF_ORIG_ZDOTDIR _LOAF_HAD_ZDOTDIR\n"
                "[[ -r \"${ZDOTDIR:-$HOME}/.zshrc\" ]] && source \"${ZDOTDIR:-$HOME}/.zshrc\"\n"
                "_loaf_cd() {\n"
                "    local d\n"
                "    IFS= read -r -d '' d < "
                + quotedTarget.toUtf8()
                + " || return\n"
                  "    builtin cd -- \"$d\" && zle reset-prompt\n"
                  "}\n"
                  "zle -N _loaf_cd\n"
                  "bindkey '^G^G' _loaf_cd\n";
            if (writePrivateFile(zdot + QStringLiteral("/.zshenv"), zshenv)
                && writePrivateFile(zdot + QStringLiteral("/.zshrc"), zshrc)) {
                QStringList args;
                if (qEnvironmentVariableIsSet("ZDOTDIR"))
                    args.append(QStringLiteral("_LOAF_ORIG_ZDOTDIR=")
                                + qEnvironmentVariable("ZDOTDIR"));
                args.append(QStringLiteral("ZDOTDIR=") + zdot);
                args.append(shellPath);
                fallback[QStringLiteral("program")] = envBin;
                fallback[QStringLiteral("args")] = args;
                fallback[QStringLiteral("canFollow")] = true;
            }
        }
    }
    return fallback;
}

bool LoafNative::isDirectory(const QString &path) const
{
    return QFileInfo(path).isDir();
}

bool LoafNative::isWritable(const QString &path) const
{
    return QFileInfo(path).isWritable();
}

void LoafNative::setPickerTransient(QWindow *window, const QString &parentWindow, bool modal) const
{
    if (!window)
        return;
    // Wayland needs xdg-foreign to make one window transient for another,
    // which Qt Quick does not expose; X11 window ids work.
    if (QGuiApplication::platformName() != QLatin1String("xcb") || !parentWindow.startsWith(QLatin1String("x11:")))
        return;
    bool ok = false;
    const qulonglong id = parentWindow.mid(4).toULongLong(&ok, 0);
    if (!ok || id == 0)
        return;
    QWindow *parent = QWindow::fromWinId(static_cast<WId>(id));
    if (!parent)
        return;
    window->setTransientParent(parent);
    if (modal)
        window->setModality(Qt::WindowModal);
    // fromWinId only wraps the foreign window; drop the wrapper with the picker.
    connect(window, &QObject::destroyed, parent, &QObject::deleteLater);
}

FileManager1Adaptor::FileManager1Adaptor(QObject *host, LoafNative *native)
    : QDBusAbstractAdaptor(host), m_native(native) {}

void FileManager1Adaptor::ShowFolders(const QStringList &uris, const QString &)
{
    Q_EMIT m_native->openRequested(toLocalPaths(uris), QStringLiteral("tab"));
}

void FileManager1Adaptor::ShowItems(const QStringList &uris, const QString &)
{
    Q_EMIT m_native->openRequested(toLocalPaths(uris), QStringLiteral("select"));
}

void FileManager1Adaptor::ShowItemProperties(const QStringList &uris, const QString &)
{
    Q_EMIT m_native->openRequested(toLocalPaths(uris), QStringLiteral("properties"));
}

LoafAppAdaptor::LoafAppAdaptor(QObject *host, LoafNative *native)
    : QDBusAbstractAdaptor(host), m_native(native) {}

void LoafAppAdaptor::Open(const QStringList &paths, const QString &mode)
{
    Q_EMIT m_native->openRequested(toLocalPaths(paths), mode.isEmpty() ? QStringLiteral("tab") : mode);
}

bool forward_to_running_instance(const rust::Vec<rust::String> &paths, rust::Str mode)
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected() || !bus.interface())
        return false;
    if (!bus.interface()->isServiceRegistered(QString::fromLatin1(kService)))
        return false;
    QStringList raw;
    for (const rust::String &p : paths)
        raw << QString::fromUtf8(p.data(), static_cast<qsizetype>(p.size()));
    QDBusMessage msg = QDBusMessage::createMethodCall(QString::fromLatin1(kService), QString::fromLatin1(kPath),
                                                      QStringLiteral("io.github.m_uvex.Loaf"), QStringLiteral("Open"));
    msg << toLocalPaths(raw) << toQString(mode);
    // A hung instance must not stall this launch for long.
    // A hung instance must not stall this process for three seconds before
    // it can decide whether to forward the open request.
    QDBusMessage reply = bus.call(msg, QDBus::Block, 500);
    return reply.type() == QDBusMessage::ReplyMessage;
}

int LoafNative::systemScrollLines() const
{
    int lines = QGuiApplication::styleHints()->wheelScrollLines();
    return lines > 0 ? lines : 3;
}

void LoafNative::setScrollStrength(int value)
{
    int clamped = std::clamp(value, 1, 100);
    if (m_scrollStrength != clamped) {
        m_scrollStrength = clamped;
        Q_EMIT scrollStrengthChanged();
    }
}

void LoafNative::setAnimate(bool value)
{
    if (m_animate != value) {
        m_animate = value;
        Q_EMIT animateChanged();
    }
}

void LoafNative::cancelScrollAnimation()
{
    Q_EMIT cancelScrollRequested();
}

void LoafNative::setApplicationFont(const QString &family, int weight)
{
    QFont f;
    const QString trimmed = family.trimmed();
    if (trimmed.isEmpty()) {
        f = g_initialAppFont;
    } else {
        f.setFamily(trimmed);
    }
    if (weight > 0) {
        f.setWeight(static_cast<QFont::Weight>(std::clamp(weight, 100, 900)));
    }
    QGuiApplication::setFont(f);
}

QString LoafNative::systemFontFamily() const
{
    captureInitialAppFont();
    QString family = g_initialAppFontCaptured ? g_initialAppFont.family() : QString();
    if (family.isEmpty() && QGuiApplication::instance())
        family = QGuiApplication::font().family();
    if (family.isEmpty())
        family = QFontDatabase::systemFont(QFontDatabase::GeneralFont).family();
    return family;
}

QStringList LoafNative::systemFontFamilies() const
{
    return QFontDatabase::families();
}

QString LoafNative::elideFileName(const QString &name, const QFont &font, qreal maxWidth,
                                  int maxLines, bool isDir) const
{
    if (name.isEmpty() || maxWidth <= 0.0)
        return name;

    const int lines = std::max(1, maxLines);
    const QFontMetricsF fm(font);
    const qreal advance = fm.horizontalAdvance(name);
    if (advance <= maxWidth - 4.0)
        return name;

    const std::optional<qsizetype> lastStart = overflowLastLineStart(name, font, maxWidth, lines);
    if (!lastStart.has_value())
        return name;

    const qsizetype extStart = extensionStartIndex(name, isDir);
    if (lines == 1)
        return elideLineWithExtension(name, extStart, fm, font, maxWidth);

    const QString prefix = name.left(*lastStart);
    const QString remainder = name.sliced(*lastStart);
    const qsizetype remExt = (extStart >= *lastStart) ? (extStart - *lastStart) : -1;
    return prefix + QLatin1Char('\n') + elideLineWithExtension(remainder, remExt, fm, font, maxWidth);
}

QStringList LoafNative::monospaceFontFamilies() const
{
    QStringList out;
    const QStringList all = QFontDatabase::families();
    for (const QString &fam : all) {
        if (QFontDatabase::isFixedPitch(fam))
            out.append(fam);
    }
    return out;
}

void LoafNative::computeChecksums(const QString &path)
{
    QPointer<LoafNative> self(this);
    std::thread([self, path]() {
        QFile file(path);
        if (!file.open(QIODevice::ReadOnly)) {
            const QString err = file.errorString();
            if (self) {
                QMetaObject::invokeMethod(self, [self, path, err]() {
                    if (self) Q_EMIT self->checksumsReady(path, QString(), QString(), err);
                }, Qt::QueuedConnection);
            }
            return;
        }
        QCryptographicHash md5(QCryptographicHash::Md5);
        QCryptographicHash sha256(QCryptographicHash::Sha256);
        QByteArray buf(256 * 1024, Qt::Uninitialized);
        while (!file.atEnd()) {
            const qint64 n = file.read(buf.data(), buf.size());
            if (n < 0) {
                const QString err = file.errorString();
                if (self) {
                    QMetaObject::invokeMethod(self, [self, path, err]() {
                        if (self) Q_EMIT self->checksumsReady(path, QString(), QString(), err);
                    }, Qt::QueuedConnection);
                }
                return;
            }
            if (n > 0) {
                md5.addData(QByteArrayView(buf.constData(), n));
                sha256.addData(QByteArrayView(buf.constData(), n));
            }
        }
        const QString md5Hex = QString::fromLatin1(md5.result().toHex());
        const QString sha256Hex = QString::fromLatin1(sha256.result().toHex());
        if (self) {
            QMetaObject::invokeMethod(self, [self, path, md5Hex, sha256Hex]() {
                if (self) Q_EMIT self->checksumsReady(path, md5Hex, sha256Hex, QString());
            }, Qt::QueuedConnection);
        }
    }).detach();
}

// Symbolic theme icons painted in one colour, on any render backend.
// The id is "<colour without #>/<percent-encoded file path>".
class TintProvider : public QQuickImageProvider
{
public:
    TintProvider() : QQuickImageProvider(QQuickImageProvider::Image) {}

    QImage requestImage(const QString &id, QSize *size, const QSize &requested) override
    {
        const qsizetype slash = id.indexOf(QLatin1Char('/'));
        const QColor color(QLatin1Char('#') + id.left(slash));
        QImageReader reader(QUrl::fromPercentEncoding(id.mid(slash + 1).toUtf8()));
        const QSize target = requested.isValid() && !requested.isEmpty() ? requested : QSize(48, 48);
        reader.setScaledSize(reader.size().isValid()
                                 ? reader.size().scaled(target, Qt::KeepAspectRatio)
                                 : target);
        QImage image = reader.read().convertToFormat(QImage::Format_ARGB32_Premultiplied);
        if (!image.isNull()) {
            QPainter painter(&image);
            painter.setCompositionMode(QPainter::CompositionMode_SourceIn);
            painter.fillRect(image.rect(), color);
        }
        if (size)
            *size = image.size();
        return image;
    }
};

class WheelEventFilter : public QObject
{
public:
    explicit WheelEventFilter(LoafNative *native, QObject *parent = nullptr)
        : QObject(parent), m_native(native)
    {
        m_anim = new QVariantAnimation(this);
        m_anim->setDuration(160);
        m_anim->setEasingCurve(QEasingCurve::OutCubic);

        connect(m_anim, &QVariantAnimation::valueChanged, this, [this](const QVariant &value) {
            if (!m_activeItem) {
                m_anim->stop();
                return;
            }
            const char *prop = (m_activeAxis == Axis::X) ? "contentX" : "contentY";
            qreal currentVal = m_activeItem->property(prop).toReal();
            if (std::abs(currentVal - m_lastWrittenOffset) > 0.5) {
                // External or programmatic movement detected; stop animation.
                m_anim->stop();
                return;
            }

            qreal nextVal = value.toReal();
            qreal maxOffset = getMaxOffset(m_activeItem, m_activeAxis);
            nextVal = std::clamp(nextVal, getMinOffset(m_activeItem, m_activeAxis), maxOffset);
            m_lastWrittenOffset = nextVal;
            m_activeItem->setProperty(prop, nextVal);
        });

        connect(m_anim, &QVariantAnimation::finished, this, [this]() {
            m_activeItem.clear();
        });

        connect(m_native, &LoafNative::cancelScrollRequested, this, [this]() {
            cancelAnimation();
        });
        connect(m_native, &LoafNative::animateChanged, this, [this]() {
            if (!m_native->animate())
                cancelAnimation();
        });
    }

    void cancelAnimation()
    {
        if (m_anim && m_anim->state() == QAbstractAnimation::Running) {
            m_anim->stop();
        }
        for (const auto &conn : m_itemConnections) {
            QObject::disconnect(conn);
        }
        m_itemConnections.clear();
        m_activeItem.clear();
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        switch (event->type()) {
        case QEvent::MouseButtonPress:
        case QEvent::TouchBegin:
            cancelAnimation();
            break;
        case QEvent::KeyPress: {
            auto *ke = static_cast<QKeyEvent *>(event);
            switch (ke->key()) {
            case Qt::Key_Up:
            case Qt::Key_Down:
            case Qt::Key_Left:
            case Qt::Key_Right:
            case Qt::Key_PageUp:
            case Qt::Key_PageDown:
            case Qt::Key_Home:
            case Qt::Key_End:
                cancelAnimation();
                break;
            default:
                break;
            }
            if (ke->key() == Qt::Key_Space && !ke->isAutoRepeat()
                    && ke->modifiers() == Qt::NoModifier && !m_spaceHeld) {
                m_spacePressTime = QDateTime::currentMSecsSinceEpoch();
                m_spaceHeld = true;
                Q_EMIT m_native->spacePressed();
            }
            break;
        }
        case QEvent::KeyRelease: {
            auto *ke = static_cast<QKeyEvent *>(event);
            if (ke->key() == Qt::Key_Space && !ke->isAutoRepeat()) {
                qint64 held = QDateTime::currentMSecsSinceEpoch() - m_spacePressTime;
                bool wasHeld = m_spaceHeld;
                m_spaceHeld = false;
                if (wasHeld) {
                    Q_EMIT m_native->spaceReleased(held);
                }
            }
            break;
        }
        case QEvent::Wheel: {
            // Wheel input starts at the QQuickWindow with window coordinates.
            // Item-level copies use item-local coordinates and belong to the
            // item (the embedded terminal handles its own wheel scrolling).
            if (!qobject_cast<QQuickWindow *>(watched))
                break;
            auto *we = static_cast<QWheelEvent *>(event);
            if (we->modifiers() & Qt::ControlModifier) {
                cancelAnimation();
                int dy = we->angleDelta().y();
                if (dy == 0)
                    dy = we->pixelDelta().y() * 40;
                m_accumulatedZoomDelta += dy;
                if (std::abs(m_accumulatedZoomDelta) >= 120) {
                    int steps = m_accumulatedZoomDelta / 120;
                    m_accumulatedZoomDelta %= 120;
                    Q_EMIT m_native->ctrlScroll(steps > 0 ? 1 : -1);
                }
                we->accept();
                return true;
            }

            m_accumulatedZoomDelta = 0;

            const bool hasPixelDelta = (we->pixelDelta().x() != 0 || we->pixelDelta().y() != 0);
            const bool hasAngleDelta = (we->angleDelta().x() != 0 || we->angleDelta().y() != 0);
            const auto *dev = we->pointingDevice();
            const bool isExplicitTouchPad = (dev && dev->type() == QInputDevice::DeviceType::TouchPad);
            const bool isNotSynthesized = (we->source() == Qt::MouseEventNotSynthesized);
            // Wayland reports wheel/finger source per event, even with a shared TouchPad device.
            const bool isWayland = QGuiApplication::platformName().startsWith(QLatin1String("wayland"));
            const bool isDiscreteMouseWheel = (we->phase() == Qt::NoScrollPhase)
                                              && hasAngleDelta
                                              && (!isExplicitTouchPad || isWayland)
                                              && isNotSynthesized;
            const bool isContinuous = !isDiscreteMouseWheel && (hasPixelDelta || (we->phase() != Qt::NoScrollPhase));

            if (isContinuous) {
                QPointF fingers = we->pixelDelta().isNull() ? QPointF(we->angleDelta()) / 4.0 : QPointF(we->pixelDelta());
                // Sign as seen on a real touchpad: a left to right swipe is positive.
                if (we->inverted())
                    fingers = -fingers;
                Q_EMIT m_native->touchpadScroll(fingers.x(), fingers.y(), int(we->phase()));
                cancelAnimation();
            }

            auto *window = static_cast<QQuickWindow *>(watched);
            if (window->contentItem()) {
                QQuickItem *flickable = findScrollableAt(window->contentItem(), we->position());
                if (flickable) {
                    int lines = m_native->systemScrollLines();
                    qreal stepPerLine = 40.0;
                    qreal dy = 0.0;
                    qreal dx = 0.0;

                    if (we->pixelDelta().y() != 0) {
                        dy = we->pixelDelta().y() * (lines / 3.0);
                    } else if (we->angleDelta().y() != 0) {
                        dy = (we->angleDelta().y() / 120.0) * lines * stepPerLine;
                    }

                    if (we->pixelDelta().x() != 0) {
                        dx = we->pixelDelta().x() * (lines / 3.0);
                    } else if (we->angleDelta().x() != 0) {
                        dx = (we->angleDelta().x() / 120.0) * lines * stepPerLine;
                    }

                    const qreal strength = m_native->scrollStrength();
                    // 33 is 1.0x; above it the slider ramps up to 125/33 at 100.
                    const qreal extendedStrength = strength <= 33.0 ? strength
                        : 33.0 + (strength - 33.0) * (125.0 - 33.0) / (100.0 - 33.0);
                    const qreal factor = extendedStrength / 33.0;
                    dy *= factor;
                    dx *= factor;

                    qreal contentY = flickable->property("contentY").toReal();
                    qreal minY = getMinOffset(flickable, Axis::Y);
                    qreal maxY = getMaxOffset(flickable, Axis::Y);

                    qreal contentX = flickable->property("contentX").toReal();
                    qreal minX = getMinOffset(flickable, Axis::X);
                    qreal maxX = getMaxOffset(flickable, Axis::X);

                    Axis targetAxis = Axis::None;
                    qreal delta = 0.0;
                    if (maxY > minY && dy != 0.0) {
                        targetAxis = Axis::Y;
                        delta = dy;
                    } else if (maxX > minX && (dx != 0.0 || dy != 0.0)) {
                        targetAxis = Axis::X;
                        delta = (dx != 0.0) ? dx : dy;
                    }

                    if (targetAxis == Axis::None)
                        return false;

                    // --- Scroll acceleration ---
                    // Detect rapid wheel events in the same direction (free-spin mouse wheels).
                    // Each event arrives ~1-4ms apart when spinning fast. Chain them to multiply delta.
                    const qint64 now = QDateTime::currentMSecsSinceEpoch();
                    const qint64 dt = now - m_lastWheelTime;
                    const bool sameDirection = (delta > 0 && m_lastWheelDelta > 0) || (delta < 0 && m_lastWheelDelta < 0);

                    if (dt <= kAccelWindowMs && sameDirection && m_lastWheelDelta != 0.0) {
                        // Rapid same-direction event: grow acceleration factor
                        m_accelFactor = std::min(m_accelFactor * kAccelGrowth, kAccelMaxFactor);
                    } else {
                        // Direction changed or too much time passed: reset to base
                        m_accelFactor = kAccelBaseFactor;
                    }
                    m_lastWheelTime = now;
                    m_lastWheelDelta = delta;

                    // Apply acceleration to the delta
                    delta *= m_accelFactor;
                    // --- End scroll acceleration ---

                    // Touchpad gestures, pixel deltas and disabled animation scroll immediately.
                    if (isContinuous || !m_native->animate()) {
                        cancelAnimation();
                        if (targetAxis == Axis::Y) {
                            qreal newY = std::clamp(contentY - delta, minY, maxY);
                            flickable->setProperty("contentY", newY);
                        } else {
                            qreal newX = std::clamp(contentX - delta, minX, maxX);
                            flickable->setProperty("contentX", newX);
                        }
                        we->accept();
                        return true;
                    }

                    // Mouse wheel with animation on: ease toward the target.
                    if (m_activeItem != flickable || m_activeAxis != targetAxis) {
                        cancelAnimation();
                        m_activeItem = flickable;
                        m_activeAxis = targetAxis;
                        hookItemSignals(flickable);
                    }

                    const char *prop = (targetAxis == Axis::X) ? "contentX" : "contentY";
                    qreal minOffset = (targetAxis == Axis::X) ? minX : minY;
                    qreal maxOffset = (targetAxis == Axis::X) ? maxX : maxY;
                    qreal currentPos = std::clamp(flickable->property(prop).toReal(), minOffset, maxOffset);
                    flickable->setProperty(prop, currentPos);

                    if (m_anim->state() == QAbstractAnimation::Running) {
                        if (std::abs(currentPos - m_lastWrittenOffset) > 0.5) {
                            cancelAnimation();
                            m_activeItem = flickable;
                            m_activeAxis = targetAxis;
                            hookItemSignals(flickable);
                        }
                    }

                    qreal startPos = currentPos;
                    qreal baseTarget = currentPos;
                    if (m_anim->state() == QAbstractAnimation::Running) {
                        bool sameDirection = (delta > 0 && m_targetOffset < currentPos) ||
                                             (delta < 0 && m_targetOffset > currentPos);
                        if (sameDirection) {
                            baseTarget = m_targetOffset;
                        } else {
                            // Direction reversal: reanchor immediately to current position
                            baseTarget = currentPos;
                        }
                    }

                    qreal targetPos = std::clamp(baseTarget - delta, minOffset, maxOffset);
                    m_targetOffset = targetPos;
                    m_lastWrittenOffset = currentPos;

                    m_anim->stop();
                    m_anim->setStartValue(startPos);
                    m_anim->setEndValue(targetPos);
                    m_anim->start();

                    we->accept();
                    return true;
                }
            }
            break;
        }
        default:
            break;
        }
        return false;
    }

private:
    enum class Axis { None, X, Y };

    // Scroll acceleration: tracks rapid wheel events in the same direction.
    // When user spins the wheel fast (e.g., Logitech MX Master free-spin mode),
    // each event arrives ~1-4ms apart. We detect this and multiply the delta.
    static constexpr int kAccelWindowMs = 60;      // Max time between events to chain acceleration
    static constexpr qreal kAccelBaseFactor = 1.0; // Base multiplier
    static constexpr qreal kAccelMaxFactor = 8.0;  // Cap multiplier at 8x
    static constexpr qreal kAccelGrowth = 1.35;    // Multiply factor per rapid event

    qint64 m_lastWheelTime = 0;          // Timestamp of last wheel event (ms)
    qreal m_lastWheelDelta = 0.0;        // Delta of last wheel event (for direction)
    qreal m_accelFactor = kAccelBaseFactor; // Current acceleration multiplier

    static qreal getMinOffset(QQuickItem *item, Axis axis)
    {
        const bool horizontal = axis == Axis::X;
        return item->property(horizontal ? "originX" : "originY").toReal()
            - item->property(horizontal ? "leftMargin" : "topMargin").toReal();
    }

    static qreal getMaxOffset(QQuickItem *item, Axis axis)
    {
        const bool horizontal = axis == Axis::X;
        return std::max(getMinOffset(item, axis),
            item->property(horizontal ? "originX" : "originY").toReal()
            + item->property(horizontal ? "contentWidth" : "contentHeight").toReal()
            - (horizontal ? item->width() : item->height())
            + item->property(horizontal ? "rightMargin" : "bottomMargin").toReal());
    }

    void hookItemSignals(QQuickItem *item)
    {
        for (const auto &conn : m_itemConnections) {
            QObject::disconnect(conn);
        }
        m_itemConnections.clear();

        if (!item) return;

        m_itemConnections.push_back(
            connect(item, &QObject::destroyed, this, [this]() {
                cancelAnimation();
            })
        );
        m_itemConnections.push_back(
            connect(item, &QQuickItem::visibleChanged, this, [this]() {
                if (m_activeItem && !m_activeItem->isVisible())
                    cancelAnimation();
            })
        );

        QVariant modelVar = item->property("model");
        if (modelVar.isValid()) {
            auto *model = modelVar.value<QAbstractItemModel *>();
            if (model) {
                m_itemConnections.push_back(
                    connect(model, &QAbstractItemModel::modelAboutToBeReset, this, [this]() {
                        cancelAnimation();
                    })
                );
                m_itemConnections.push_back(
                    connect(model, &QAbstractItemModel::layoutAboutToBeChanged, this, [this]() {
                        cancelAnimation();
                    })
                );
            }
        }
    }

    static QQuickItem *findScrollableAt(QQuickItem *parent, const QPointF &pos)
    {
        if (!parent || !parent->isVisible() || !parent->isEnabled())
            return nullptr;
        const auto children = parent->childItems();
        for (int i = children.size() - 1; i >= 0; --i) {
            QQuickItem *child = children.at(i);
            if (!child->isVisible() || !child->isEnabled())
                continue;
            QPointF childPos = child->mapFromItem(parent, pos);
            if (child->contains(childPos)) {
                QQuickItem *found = findScrollableAt(child, childPos);
                if (found)
                    return found;
            }
        }
        if (parent->inherits("QQuickFlickable"))
            return parent;
        return nullptr;
    }

    LoafNative *m_native;
    int m_accumulatedZoomDelta = 0;
    qint64 m_spacePressTime = 0;
    bool m_spaceHeld = false;

    QVariantAnimation *m_anim = nullptr;
    QPointer<QQuickItem> m_activeItem;
    Axis m_activeAxis = Axis::None;
    qreal m_lastWrittenOffset = 0.0;
    qreal m_targetOffset = 0.0;
    std::vector<QMetaObject::Connection> m_itemConnections;
};

void setup_engine(QQmlApplicationEngine &engine, const rust::Vec<rust::String> &paths, rust::Str mode)
{
    qmlRegisterType<m3shapes::MaterialShape>("M3Shapes", 1, 0, "MaterialShape");
    qmlRegisterType<LoafSyntaxHighlighter>("LoafEditor", 1, 0, "SyntaxHighlighter");
    qmlRegisterType<AnnotationCanvas>("LoafEditor", 1, 0, "AnnotationCanvas");
    engine.addImportPath(QStringLiteral("qrc:/qt/qml"));
    // QMLTermWidget ships inside the install prefix beside the binary.
    engine.addImportPath(QDir(QCoreApplication::applicationDirPath() + QStringLiteral("/../lib/loaf/qml")).absolutePath());
    // An AppImage must use its own Qt modules, not incompatible host Qt modules.
    if (!qEnvironmentVariableIsSet("APPIMAGE")) {
        for (const char *p : {"/usr/lib/x86_64-linux-gnu/qt6/qml", "/usr/lib/qt6/qml", "/usr/lib64/qt6/qml"}) {
            if (QDir(QString::fromLatin1(p)).exists()) {
                engine.addImportPath(QString::fromLatin1(p));
                break;
            }
        }
    }

    auto *native = new LoafNative(&engine);
    QCoreApplication::instance()->installEventFilter(native);
    QStringList raw;
    for (const rust::String &p : paths)
        raw << QString::fromUtf8(p.data(), static_cast<qsizetype>(p.size()));
    // mode: "tab" or "mini", optionally with ",new-window" or ",portal".
    const QString modeStr = toQString(mode);
    const bool newWindow = modeStr.contains(QLatin1String("new-window"));
    const bool portalMode = modeStr.contains(QLatin1String("portal"));
    native->setPortalMode(portalMode);
    native->setNewWindowMode(newWindow);
    native->queueOpen(toLocalPaths(raw), modeStr.section(QLatin1Char(','), 0, 0));

    QDBusConnection bus = QDBusConnection::sessionBus();
    // A separate window or an admin (root) instance must not take over the
    // user's services.
    if (bus.isConnected() && !native->isAdmin() && !newWindow) {
        // One object per path, each exporting just its own interface.
        auto *appObj = new QObject(native);
        new LoafAppAdaptor(appObj, native);
        auto *fmObj = new QObject(native);
        new FileManager1Adaptor(fmObj, native);
        if (bus.registerService(QString::fromLatin1(kService)))
            bus.registerObject(QString::fromLatin1(kPath), appObj, QDBusConnection::ExportAdaptors);
        else
            qWarning("loaf: another instance already owns %s", kService);
        // FileManager1 stays with whichever file manager claimed it first.
        if (bus.registerService(QStringLiteral("org.freedesktop.FileManager1")))
            bus.registerObject(QStringLiteral("/org/freedesktop/FileManager1"), fmObj, QDBusConnection::ExportAdaptors);

        // The portal backend serves file chooser requests on demand; in
        // portal mode (D-Bus activation) it is the reason we are running,
        // so losing the race to another backend means there is nothing to
        // do and the process can exit quietly.
        if (!native->initPortal(portalMode)) {
            if (portalMode)
                QTimer::singleShot(0, QCoreApplication::instance(), &QCoreApplication::quit);
            else
                qWarning("loaf: another backend already owns org.freedesktop.impl.portal.desktop.loaf");
        }
    }
    if (portalMode)
        // Only picker windows are shown; the process exits when the last
        // one closes and no file manager window was opened meanwhile.
        QGuiApplication::setQuitOnLastWindowClosed(false);

    languageState.engine = &engine;
    // Fallback when no catalogue matches: no translator, source (English)
    // strings render unchanged.
    installTranslatorFor(resolvedLocale());

    // Shared links keep the process alive in the tray after the last window
    // closes; the tray asks for a window through the usual open request.
    QObject::connect(ShareTray::instance(), &ShareTray::openWindowRequested, native, [native] {
        Q_EMIT native->openRequested(QStringList(), QStringLiteral("window"));
    });
    QObject::connect(ShareTray::instance(), &ShareTray::showShareRequested, native,
                     [native](const QString &shareId) {
                         Q_EMIT native->shareDialogRequested(shareId);
                     });

    QPixmapCache::setCacheLimit(4096);
    engine.rootContext()->setContextProperty(QStringLiteral("nativeBridge"), native);
    engine.addImageProvider(QStringLiteral("thumb"), new ThumbnailProvider);
    engine.addImageProvider(QStringLiteral("tint"), new TintProvider);

    auto *wheelFilter = new WheelEventFilter(native, &engine);
    QCoreApplication::instance()->installEventFilter(wheelFilter);
}

void set_application_language(rust::Str localeName)
{
    storeRequestedLocale(localeName);
}

void apply_language(rust::Str localeName)
{
    const QLocale locale = storeRequestedLocale(localeName);
    installTranslatorFor(locale);
    if (languageState.engine)
        languageState.engine->retranslate();
}

// Every embedded or downloaded catalogue, labelled in its own language.
// languages.json only overrides the label where Qt's own name reads badly.
rust::String languages_json()
{
    QHash<QString, QString> overrides;
    QFile file(QStringLiteral(":/loaf/settings/languages.json"));
    if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        const QJsonArray entries = QJsonDocument::fromJson(file.readAll()).array();
        for (const QJsonValue &entry : entries) {
            const QJsonObject object = entry.toObject();
            overrides.insert(object.value(QStringLiteral("value")).toString(),
                object.value(QStringLiteral("label")).toString());
        }
    }

    QStringList codes;
    for (const QString &dir : {QStringLiteral(":/i18n"), downloadedTranslationsDir()}) {
        const QStringList names = QDir(dir).entryList({QStringLiteral("loaf_*.qm")}, QDir::Files);
        for (const QString &name : names) {
            const QString code = name.mid(5, name.size() - 8);
            if (!codes.contains(code))
                codes << code;
        }
    }

    QHash<QString, QString> labels;
    QHash<QString, int> uses;
    for (const QString &code : std::as_const(codes)) {
        QString label = overrides.value(code);
        if (label.isEmpty()) {
            const QLocale locale(code);
            label = locale == QLocale::c() ? code : locale.nativeLanguageName();
            if (label.isEmpty())
                label = code;
            label[0] = label.at(0).toUpper();
        }
        labels.insert(code, label);
        ++uses[label];
    }
    // Variants such as pt_BR and pt_PT need their region to be told apart.
    for (const QString &code : std::as_const(codes)) {
        if (uses.value(labels.value(code)) > 1)
            labels[code] += QStringLiteral(" (%1)").arg(QLocale(code).nativeTerritoryName());
    }
    std::sort(codes.begin(), codes.end(), [&labels](const QString &a, const QString &b) {
        return QString::localeAwareCompare(labels.value(a), labels.value(b)) < 0;
    });

    QJsonArray available;
    for (const QString &code : std::as_const(codes))
        available.append(QJsonObject{{QStringLiteral("value"), code}, {QStringLiteral("label"), labels.value(code)}});
    return toRust(QString::fromUtf8(QJsonDocument(available).toJson(QJsonDocument::Compact)));
}

rust::String mime_type_for(rust::Str path, bool sniff)
{
    static QMimeDatabase db;
    return toRust(db.mimeTypeForFile(toQString(path), sniff ? QMimeDatabase::MatchDefault : QMimeDatabase::MatchExtension).name());
}

MimeFilterMatcher::MimeFilterMatcher(const rust::Vec<rust::String> &filterMimes)
{
    filterTypes.reserve(static_cast<qsizetype>(filterMimes.size()));
    for (const rust::String &filterMime : filterMimes)
        filterTypes.append(database.mimeTypeForName(toQString(filterMime)));
}

bool MimeFilterMatcher::matches(const rust::Str fileName) const
{
    const QMimeType actual = database.mimeTypeForFile(toQString(fileName), QMimeDatabase::MatchExtension);
    if (!actual.isValid())
        return false;
    for (const QMimeType &filter : filterTypes) {
        if (filter.isValid() && actual.inherits(filter.name()))
            return true;
    }
    return false;
}

std::unique_ptr<MimeFilterMatcher> new_mime_filter_matcher(const rust::Vec<rust::String> &filterMimes)
{
    return std::make_unique<MimeFilterMatcher>(filterMimes);
}

rust::String mime_comment_for(rust::Str mime)
{
    static QMimeDatabase db;
    return toRust(db.mimeTypeForName(toQString(mime)).comment());
}

QString LoafNative::saveImage(const QString &src, const QString &dest, const QString &spec) const
{
    return saveEditedImage(src, dest, spec);
}

rust::String image_dimensions(rust::Str path)
{
    QImageReader reader(toQString(path));
    reader.setAutoTransform(true);
    QSize size = reader.size();
    if (!size.isValid())
        return toRust(QString());
    if (reader.transformation() & QImageIOHandler::TransformationRotate90)
        size.transpose();
    return toRust(QStringLiteral("%1 \u00d7 %2").arg(size.width()).arg(size.height()));
}

rust::String image_seed_color(rust::Str path)
{
    QImageReader reader(toQString(path));
    reader.setAutoTransform(true);
    const QSize full = reader.size();
    if (full.isValid() && (full.width() > 128 || full.height() > 128))
        reader.setScaledSize(full.scaled(128, 128, Qt::KeepAspectRatio));
    const QImage img = reader.read().convertToFormat(QImage::Format_RGB32);
    if (img.isNull())
        return rust::String();

    // Hue histogram weighted by chroma, so the most present *vivid* colour
    // wins over large grey areas; mid lightness counts most.
    constexpr int kBins = 36;
    double weight[kBins] = {};
    double sumR[kBins] = {}, sumG[kBins] = {}, sumB[kBins] = {};
    double allR = 0, allG = 0, allB = 0;
    int count = 0;
    for (int y = 0; y < img.height(); ++y) {
        const QRgb *line = reinterpret_cast<const QRgb *>(img.constScanLine(y));
        for (int x = 0; x < img.width(); ++x) {
            const QColor c(line[x]);
            allR += c.red(); allG += c.green(); allB += c.blue(); ++count;
            const float s = c.hslSaturationF(), l = c.lightnessF();
            const int h = c.hslHue();
            if (h < 0 || s < 0.15f || l < 0.12f || l > 0.9f)
                continue;
            const double w = s * (1.0 - std::abs(l - 0.5) * 1.6);
            const int bin = std::min(kBins - 1, h * kBins / 360);
            weight[bin] += w;
            sumR[bin] += c.red() * w; sumG[bin] += c.green() * w; sumB[bin] += c.blue() * w;
        }
    }
    if (count == 0)
        return rust::String();
    int best = 0;
    for (int i = 1; i < kBins; ++i)
        if (weight[i] > weight[best]) best = i;
    QColor out;
    if (weight[best] > count * 0.01)
        out = QColor(int(sumR[best] / weight[best]), int(sumG[best] / weight[best]), int(sumB[best] / weight[best]));
    else
        out = QColor(int(allR / count), int(allG / count), int(allB / count)); // mostly grey image
    return toRust(out.name(QColor::HexRgb));
}

// True when the saved window opacity is below 1. Only then does the window
// get an alpha channel: an opaque window lets the compositor skip blending
// it every frame, which matters on integrated GPUs.
static bool wantsAlphaBuffer()
{
    QString dir = qEnvironmentVariable("XDG_CONFIG_HOME");
    if (dir.isEmpty())
        dir = QDir::homePath() + QStringLiteral("/.config");
    QFile f(dir + QStringLiteral("/loaf/config.json"));
    if (!f.open(QIODevice::ReadOnly))
        return false;
    const QJsonValue v = QJsonDocument::fromJson(f.readAll()).object().value(QStringLiteral("backgroundOpacity"));
    bool ok = v.isDouble();
    const double opacity = v.isString() ? v.toString().toDouble(&ok) : v.toDouble(1.0);
    return ok && opacity < 0.999; // 0 (fully transparent) needs alpha too
}

static bool g_alphaBuffer = false;

bool LoafNative::alphaBuffer() const
{
    return g_alphaBuffer;
}

void set_application_identity(rust::Str version, rust::Str window_class)
{
#ifdef __GLIBC__
    // Bound glibc arena growth and route >=128 KiB buffers to mmap so
    // transient image/scan allocations return to the OS promptly on free().
    (void)::mallopt(M_ARENA_MAX, 2);
    (void)::mallopt(M_MMAP_THRESHOLD, 128 * 1024);
    (void)::mallopt(M_TRIM_THRESHOLD, 128 * 1024);
#endif
    g_alphaBuffer = wantsAlphaBuffer();
    QQuickWindow::setDefaultAlphaBuffer(g_alphaBuffer);
    QCoreApplication::setApplicationVersion(toQString(version));
    // The application name is the X11 WM_CLASS instance name and the desktop
    // file id is the Wayland app id / X11 class name. Both take `--class` so
    // window rules match whichever part the compositor looks at.
    QString windowClass = toQString(window_class);
    if (windowClass.isEmpty())
        windowClass = QStringLiteral("loaf");
    QCoreApplication::setApplicationName(windowClass);
    QCoreApplication::setOrganizationName(QStringLiteral("loaf"));
    QGuiApplication::setApplicationDisplayName(QStringLiteral("Loaf"));
    QGuiApplication::setDesktopFileName(windowClass);
}

static QString kmtpServiceName()
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (QDBusConnectionInterface *iface = bus.interface()) {
        for (const char *candidate : {"org.kde.kmtpd5", "org.kde.kiod6", "org.kde.kiod5"}) {
            const QString name = QString::fromLatin1(candidate);
            if (iface->isServiceRegistered(name))
                return name;
        }
    }
    return QStringLiteral("org.kde.kmtpd5");
}

// Explicit messages avoid QDBusInterface's synchronous introspection before its
// timeout is set. These helpers run on Rust workers, never the GUI thread.
static QDBusMessage mtpCall(const QString &path, const QString &interface,
                           const QString &method, const QVariantList &arguments = {})
{
    auto message = QDBusMessage::createMethodCall(kmtpServiceName(), path, interface, method);
    message.setArguments(arguments);
    return QDBusConnection::sessionBus().call(message, QDBus::Block, 1500);
}

static QVariantMap mtpProperties(const QString &path, const QString &interface)
{
    QDBusReply<QVariantMap> reply = mtpCall(path, QStringLiteral("org.freedesktop.DBus.Properties"),
                                         QStringLiteral("GetAll"), {interface});
    return reply.isValid() ? reply.value() : QVariantMap{};
}

rust::String list_kmtp_devices_json()
{
    // Plain Rust unit tests do not create a Qt application / D-Bus dispatcher.
    if (!QCoreApplication::instance())
        return toRust(QStringLiteral("[]"));
    QJsonArray array;
    QDBusReply<QList<QDBusObjectPath>> reply = mtpCall(QStringLiteral("/modules/kmtpd"),
        QStringLiteral("org.kde.kmtp.Daemon"), QStringLiteral("listDevices"));
    if (!reply.isValid())
        return toRust(QStringLiteral("[]")); // KDE MTP support is optional.
    for (const auto &device : reply.value()) {
        const auto properties = mtpProperties(device.path(), QStringLiteral("org.kde.kmtp.Device"));
        const QString udi = properties.value(QStringLiteral("udi")).toString();
        if (udi.isEmpty())
            continue; // Never silently open a different device via mtp:/.
        const QString name = properties.value(QStringLiteral("friendlyName")).toString();
        const QString udiHex = QString::fromLatin1(udi.toUtf8().toHex());
        const QString url = QStringLiteral("mtp://loaf/") + udiHex + QLatin1Char('/');
        quint64 total = 0, free = 0;
        QDBusReply<QList<QDBusObjectPath>> storages = mtpCall(device.path(),
            QStringLiteral("org.kde.kmtp.Device"), QStringLiteral("listStorages"));
        if (storages.isValid()) {
            for (const auto &storage : storages.value()) {
                const auto props = mtpProperties(storage.path(), QStringLiteral("org.kde.kmtp.Storage"));
                total += props.value(QStringLiteral("maxCapacity")).toULongLong();
                free += props.value(QStringLiteral("freeSpaceInBytes")).toULongLong();
            }
        }
        array.append(QJsonObject{{QStringLiteral("name"), name}, {QStringLiteral("udi"), udi},
            {QStringLiteral("url"), url},
            {QStringLiteral("model"), name}, {QStringLiteral("total_bytes"), static_cast<double>(total)},
            {QStringLiteral("free_bytes"), static_cast<double>(free)}});
    }
    return toRust(QString::fromUtf8(QJsonDocument(array).toJson(QJsonDocument::Compact)));
}

class Mtp {
    Q_DECLARE_TR_FUNCTIONS(Mtp)
};

static rust::String mtpError(const QString &message)
{
    const QJsonObject result{{QStringLiteral("entries"), QJsonArray{}}, {QStringLiteral("error"), message}};
    return toRust(QString::fromUtf8(QJsonDocument(result).toJson(QJsonDocument::Compact)));
}

rust::String list_mtp_directory(rust::Str url)
{
    if (!QCoreApplication::instance()) {
        return mtpError(Mtp::tr("D-Bus application instance not available"));
    }

    const QString urlStr = toQString(url);
    if (!urlStr.startsWith(QStringLiteral("mtp://"))) {
        return mtpError(Mtp::tr("Invalid MTP URL scheme"));
    }

    QString pathWithoutScheme = urlStr.mid(6);
    if (pathWithoutScheme.startsWith(QLatin1String("loaf/"))) pathWithoutScheme.remove(0, 5);
    if (pathWithoutScheme.endsWith(QLatin1Char('/')))
        pathWithoutScheme.chop(1);
    if (pathWithoutScheme.contains(QLatin1Char('?')) || pathWithoutScheme.contains(QLatin1Char('#'))) {
        return mtpError(Mtp::tr("URL query and fragment are not supported"));
    }

    const QStringList parts = pathWithoutScheme.split(QLatin1Char('/'));
    if (parts.isEmpty() || parts[0].isEmpty()) {
        return mtpError(Mtp::tr("Empty MTP device identifier"));
    }

    const QString udiHex = parts[0];
    const QByteArray udiBytes = QByteArray::fromHex(udiHex.toLatin1());
    if (udiBytes.isEmpty() || udiHex != QString::fromLatin1(udiBytes.toHex())) {
        return mtpError(Mtp::tr("Invalid UDI hex encoding"));
    }
    const QString targetUdi = QString::fromUtf8(udiBytes);

    // Find the device.
    QDBusReply<QList<QDBusObjectPath>> reply = mtpCall(QStringLiteral("/modules/kmtpd"),
        QStringLiteral("org.kde.kmtp.Daemon"), QStringLiteral("listDevices"));
    if (!reply.isValid()) {
        return mtpError(Mtp::tr("KDE MTP daemon: %1").arg(reply.error().message()));
    }

    QDBusObjectPath devicePath;
    for (const auto &device : reply.value()) {
        const auto props = mtpProperties(device.path(), QStringLiteral("org.kde.kmtp.Device"));
        if (props.value(QStringLiteral("udi")).toString() == targetUdi) {
            devicePath = device;
            break;
        }
    }

    if (devicePath.path().isEmpty()) {
        return mtpError(Mtp::tr("Device is disconnected"));
    }

    // List its storages.
    QDBusReply<QList<QDBusObjectPath>> storagesReply = mtpCall(devicePath.path(),
        QStringLiteral("org.kde.kmtp.Device"), QStringLiteral("listStorages"));
    if (!storagesReply.isValid() || storagesReply.value().isEmpty()) {
        return mtpError(Mtp::tr("No storages found. Unlock the device and enable file transfer."));
    }

    // Root listing: return storage descriptions as directories
    if (parts.size() == 1) {
        QJsonArray entries;
        for (const auto &storage : storagesReply.value()) {
            const auto props = mtpProperties(storage.path(), QStringLiteral("org.kde.kmtp.Storage"));
            const QString desc = props.value(QStringLiteral("description")).toString();
            if (desc.isEmpty())
                continue;
            entries.append(QJsonObject{
                {QStringLiteral("name"), desc},
                {QStringLiteral("is_dir"), true},
                {QStringLiteral("size"), 0.0},
                {QStringLiteral("modified"), 0.0}
            });
        }
        if (entries.isEmpty())
            return mtpError(Mtp::tr("No accessible storage. Unlock the phone and enable file transfer."));
        QJsonObject res;
        res.insert(QStringLiteral("entries"), entries);
        return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
    }

    // Decode storage description from percent-encoded URL component
    const QString storageDesc = QUrl::fromPercentEncoding(parts[1].toUtf8());
    QList<QDBusObjectPath> matchingStorages;
    for (const auto &storage : storagesReply.value()) {
        const auto props = mtpProperties(storage.path(), QStringLiteral("org.kde.kmtp.Storage"));
        if (props.value(QStringLiteral("description")).toString() == storageDesc) {
            matchingStorages.append(storage);
        }
    }

    if (matchingStorages.size() > 1) {
        return mtpError(Mtp::tr("Ambiguous storage: multiple storages share the exact same description"));
    }
    if (matchingStorages.isEmpty()) {
        return mtpError(Mtp::tr("Storage not found on device"));
    }

    const QDBusObjectPath targetStoragePath = matchingStorages.first();

    // Build internal storage path: '/' + remaining decoded components joined by '/'
    QString subPath = QStringLiteral("/");
    for (int i = 2; i < parts.size(); ++i) {
        const QString decodedSeg = QUrl::fromPercentEncoding(parts[i].toUtf8());
        if (decodedSeg.isEmpty() || decodedSeg == QStringLiteral(".") || decodedSeg == QStringLiteral("..")
            || decodedSeg.contains(QLatin1Char('/')) || decodedSeg.contains(QLatin1Char('\0'))) {
            return mtpError(Mtp::tr("Invalid path component in URL"));
        }
        if (subPath.length() > 1) {
            subPath += QLatin1Char('/');
        }
        subPath += decodedSeg;
    }

    // Large folders are slow over MTP, hence the 30 s timeout.
    auto callMsg = QDBusMessage::createMethodCall(kmtpServiceName(),
        targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"), QStringLiteral("getFilesAndFolders"));
    callMsg.setArguments({subPath});
    QDBusMessage callReply = QDBusConnection::sessionBus().call(callMsg, QDBus::Block, 30000);

    if (callReply.type() != QDBusMessage::ReplyMessage) {
        return mtpError(Mtp::tr("Failed to list MTP storage: %1").arg(callReply.errorMessage()));
    }

    const QVariantList args = callReply.arguments();
    if (args.size() != 2 || callReply.signature() != QLatin1String("a(uuustxs)i")) {
        return mtpError(Mtp::tr("Unexpected response from MTP service"));
    }

    const int resultStatus = args[1].toInt();
    if (resultStatus == 1) {
        return mtpError(Mtp::tr("Path not found on MTP device"));
    } else if (resultStatus == 2) {
        return mtpError(Mtp::tr("Path is a file, not a directory"));
    } else if (resultStatus != 0) {
        return mtpError(Mtp::tr("Error listing path on MTP device"));
    }

    const QDBusArgument dbusArg = args[0].value<QDBusArgument>();
    QJsonArray entries;
    dbusArg.beginArray();
    while (!dbusArg.atEnd()) {
        quint32 itemId = 0;
        quint32 parentId = 0;
        quint32 storageId = 0;
        QString filename;
        quint64 filesize = 0;
        qint64 modificationdate = 0;
        QString filetype;

        dbusArg.beginStructure();
        dbusArg >> itemId >> parentId >> storageId >> filename >> filesize >> modificationdate >> filetype;
        dbusArg.endStructure();

        const bool isDir = (filetype == QStringLiteral("inode/directory"));
        entries.append(QJsonObject{
            {QStringLiteral("name"), filename},
            {QStringLiteral("is_dir"), isDir},
            {QStringLiteral("size"), static_cast<double>(filesize)},
            {QStringLiteral("modified"), static_cast<double>(modificationdate)}
        });
    }
    dbusArg.endArray();

    QJsonObject res;
    res.insert(QStringLiteral("entries"), entries);
    return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
}

static QMutex s_mtpTransferMutex;

rust::String mtp_operation_json(rust::Str action, rust::Str url, rust::Str argument)
{
    if (!QCoreApplication::instance()) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("D-Bus application instance not available")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    const QString actionStr = toQString(action);
    const QString urlStr = toQString(url);
    const QString argStr = toQString(argument);
    QMutexLocker<QMutex> mutationLock(actionStr == QStringLiteral("stat") ? nullptr : &s_mtpTransferMutex);

    if (!urlStr.startsWith(QStringLiteral("mtp://"))) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Invalid MTP URL scheme")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    QString pathWithoutScheme = urlStr.mid(6);
    if (pathWithoutScheme.startsWith(QLatin1String("loaf/"))) pathWithoutScheme.remove(0, 5);
    if (pathWithoutScheme.endsWith(QLatin1Char('/')))
        pathWithoutScheme.chop(1);
    if (pathWithoutScheme.contains(QLatin1Char('?')) || pathWithoutScheme.contains(QLatin1Char('#'))) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("URL query and fragment are not supported")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    const QStringList parts = pathWithoutScheme.split(QLatin1Char('/'));
    if (parts.isEmpty() || parts[0].isEmpty()) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Empty MTP device identifier")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    const QString udiHex = parts[0];
    const QByteArray udiBytes = QByteArray::fromHex(udiHex.toLatin1());
    if (udiBytes.isEmpty() || udiHex != QString::fromLatin1(udiBytes.toHex())) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Invalid UDI hex encoding")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }
    const QString targetUdi = QString::fromUtf8(udiBytes);

    // Locate device
    QDBusReply<QList<QDBusObjectPath>> reply = mtpCall(QStringLiteral("/modules/kmtpd"),
        QStringLiteral("org.kde.kmtp.Daemon"), QStringLiteral("listDevices"));
    if (!reply.isValid()) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("KDE MTP daemon is not available")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    QDBusObjectPath devicePath;
    for (const auto &device : reply.value()) {
        const auto props = mtpProperties(device.path(), QStringLiteral("org.kde.kmtp.Device"));
        if (props.value(QStringLiteral("udi")).toString() == targetUdi) {
            devicePath = device;
            break;
        }
    }

    if (devicePath.path().isEmpty()) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Device is disconnected")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    // Locate storages
    QDBusReply<QList<QDBusObjectPath>> storagesReply = mtpCall(devicePath.path(),
        QStringLiteral("org.kde.kmtp.Device"), QStringLiteral("listStorages"));
    if (!storagesReply.isValid() || storagesReply.value().isEmpty()) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("No storages found. Unlock the device and enable file transfer.")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    // Reject mutations on device root
    if (parts.size() <= 1 && actionStr != QStringLiteral("stat")) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Mutations on device root are not supported")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    if (parts.size() == 1 && actionStr == QStringLiteral("stat")) {
        // Synthesize metadata for device root
        const auto devProps = mtpProperties(devicePath.path(), QStringLiteral("org.kde.kmtp.Device"));
        const QString friendlyName = devProps.value(QStringLiteral("friendlyName")).toString();
        const QJsonObject res{
            {QStringLiteral("exists"), true},
            {QStringLiteral("name"), friendlyName.isEmpty() ? QStringLiteral("Phone") : friendlyName},
            {QStringLiteral("is_dir"), true},
            {QStringLiteral("size"), 0.0},
            {QStringLiteral("modified"), 0.0}
        };
        return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
    }

    // Match storage description
    const QString storageDesc = QUrl::fromPercentEncoding(parts[1].toUtf8());
    QList<QDBusObjectPath> matchingStorages;
    for (const auto &storage : storagesReply.value()) {
        const auto props = mtpProperties(storage.path(), QStringLiteral("org.kde.kmtp.Storage"));
        if (props.value(QStringLiteral("description")).toString() == storageDesc) {
            matchingStorages.append(storage);
        }
    }

    if (matchingStorages.size() > 1) {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Ambiguous storage: multiple storages share the exact same description")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }
    if (matchingStorages.isEmpty()) {
        if (actionStr == QStringLiteral("stat")) {
            const QJsonObject res{{QStringLiteral("exists"), false}};
            return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
        }
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Storage not found on device")}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }

    const QDBusObjectPath targetStoragePath = matchingStorages.first();

    // Storage root checks
    if (parts.size() == 2) {
        if (actionStr == QStringLiteral("stat")) {
            const QJsonObject res{
                {QStringLiteral("exists"), true},
                {QStringLiteral("name"), storageDesc},
                {QStringLiteral("is_dir"), true},
                {QStringLiteral("size"), 0.0},
                {QStringLiteral("modified"), 0.0}
            };
            return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
        } else if (actionStr != QStringLiteral("mkdir") && actionStr != QStringLiteral("upload")) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Cannot rename or delete storage root")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
    }

    // Build internal storage path
    QString subPath = QStringLiteral("/");
    for (int i = 2; i < parts.size(); ++i) {
        const QString decodedSeg = QUrl::fromPercentEncoding(parts[i].toUtf8());
        if (decodedSeg.isEmpty() || decodedSeg == QStringLiteral(".") || decodedSeg == QStringLiteral("..")
            || decodedSeg.contains(QLatin1Char('/')) || decodedSeg.contains(QLatin1Char('\0'))) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Invalid path component in URL")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        if (subPath.length() > 1) {
            subPath += QLatin1Char('/');
        }
        subPath += decodedSeg;
    }

    const QString kmtpService = kmtpServiceName();

    if (actionStr == QStringLiteral("stat")) {
        auto msg = QDBusMessage::createMethodCall(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"), QStringLiteral("getFileMetadata"));
        msg.setArguments({subPath});
        QDBusMessage reply = QDBusConnection::sessionBus().call(msg, QDBus::Block, 30000);
        if (reply.type() != QDBusMessage::ReplyMessage) {
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("D-Bus call getFileMetadata failed: %1").arg(reply.errorMessage())}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        const QVariantList args = reply.arguments();
        if (args.isEmpty() || reply.signature() != QLatin1String("(uuustxs)")) {
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("Unexpected getFileMetadata response signature")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        const QDBusArgument arg = args[0].value<QDBusArgument>();
        quint32 itemId = 0, parentId = 0, storageId = 0;
        QString filename;
        quint64 filesize = 0;
        qint64 modificationdate = 0;
        QString filetype;
        arg.beginStructure();
        arg >> itemId >> parentId >> storageId >> filename >> filesize >> modificationdate >> filetype;
        arg.endStructure();

        if (itemId == 0) {
            const QJsonObject res{{QStringLiteral("exists"), false}};
            return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
        }
        const bool isDir = (filetype == QStringLiteral("inode/directory"));
        const QJsonObject res{
            {QStringLiteral("exists"), true},
            {QStringLiteral("name"), filename},
            {QStringLiteral("is_dir"), isDir},
            {QStringLiteral("size"), static_cast<double>(filesize)},
            {QStringLiteral("modified"), static_cast<double>(modificationdate)}
        };
        return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
    } else if (actionStr == QStringLiteral("mkdir")) {
        if (argStr.isEmpty() || argStr == QStringLiteral(".") || argStr == QStringLiteral("..")
            || argStr.contains(QLatin1Char('/')) || argStr.contains(QLatin1Char('\0'))) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Invalid directory name")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        QString targetPath = subPath;
        if (targetPath.length() > 1) {
            targetPath += QLatin1Char('/');
        }
        targetPath += argStr;

        auto msg = QDBusMessage::createMethodCall(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"), QStringLiteral("createFolder"));
        msg.setArguments({targetPath});
        QDBusMessage reply = QDBusConnection::sessionBus().call(msg, QDBus::Block, 30000);
        if (reply.type() != QDBusMessage::ReplyMessage) {
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("D-Bus call createFolder failed: %1").arg(reply.errorMessage())}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        const qint64 ret = reply.arguments().value(0).toLongLong();
        if (ret > 0) {
            const QJsonObject res{{QStringLiteral("ok"), true}};
            return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
        } else if (ret == -1) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Directory already exists")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        } else if (ret == -2) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("File blocks directory creation")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        } else {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Failed to create folder on MTP device")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
    } else if (actionStr == QStringLiteral("rename")) {
        if (subPath == QStringLiteral("/")) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Cannot rename storage root")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        if (argStr.isEmpty() || argStr == QStringLiteral(".") || argStr == QStringLiteral("..")
            || argStr.contains(QLatin1Char('/')) || argStr.contains(QLatin1Char('\0'))) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Invalid new name for rename")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        const QString renamedUrl = urlStr.left(urlStr.lastIndexOf(QLatin1Char('/')) + 1)
            + QString::fromLatin1(QUrl::toPercentEncoding(argStr));
        const rust::String targetUrl = toRust(renamedUrl);
        const rust::String targetReply = mtp_operation_json(rust::Str("stat"), targetUrl, rust::Str(""));
        const QJsonObject targetState = QJsonDocument::fromJson(QByteArray(targetReply.data(), static_cast<qsizetype>(targetReply.size()))).object();
        if (targetState.contains(QStringLiteral("error")) || targetState.value(QStringLiteral("exists")).toBool())
            return mtpError(Mtp::tr("Rename target already exists or could not be checked"));
        auto msg = QDBusMessage::createMethodCall(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"), QStringLiteral("setFileName"));
        msg.setArguments({subPath, argStr});
        QDBusMessage reply = QDBusConnection::sessionBus().call(msg, QDBus::Block, 30000);
        if (reply.type() != QDBusMessage::ReplyMessage) {
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("D-Bus call setFileName failed: %1").arg(reply.errorMessage())}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        const int ret = reply.arguments().value(0).toInt();
        if (ret == 0) {
            const QJsonObject res{{QStringLiteral("ok"), true}};
            return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
        } else {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Failed to rename object on MTP device (code %1)").arg(ret)}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
    } else if (actionStr == QStringLiteral("delete")) {
        if (subPath == QStringLiteral("/")) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Cannot delete storage root")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        auto msg = QDBusMessage::createMethodCall(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"), QStringLiteral("deleteObject"));
        msg.setArguments({subPath});
        QDBusMessage reply = QDBusConnection::sessionBus().call(msg, QDBus::Block, 30000);
        if (reply.type() != QDBusMessage::ReplyMessage) {
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("D-Bus call deleteObject failed: %1").arg(reply.errorMessage())}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        const int ret = reply.arguments().value(0).toInt();
        if (ret == 0) {
            const QJsonObject res{{QStringLiteral("ok"), true}};
            return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
        } else {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Failed to delete object on MTP device (code %1)").arg(ret)}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
    } else if (actionStr == QStringLiteral("download")) {
        if (subPath == QStringLiteral("/")) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Cannot download storage root")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        if (argStr.isEmpty() || !QDir::isAbsolutePath(argStr)) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Local destination must be an absolute path")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        const QByteArray localPathBytes = argStr.toUtf8();
        const int rawFd = ::open(localPathBytes.constData(), O_CREAT | O_EXCL | O_WRONLY, 0644);
        if (rawFd < 0) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Failed to create destination file (already exists or permission denied)")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        MtpTransferReceiver receiver;
        bool conn1 = QDBusConnection::sessionBus().connect(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
            QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
        bool conn2 = QDBusConnection::sessionBus().connect(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
            QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));

        if (!conn1) {
            ::close(rawFd);
            ::unlink(localPathBytes.constData());
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("Failed to connect to storage copyFinished signal")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        QDBusUnixFileDescriptor dbusFd(rawFd);
        auto msg = QDBusMessage::createMethodCall(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"), QStringLiteral("getFileToFileDescriptor"));
        msg.setArguments({QVariant::fromValue(dbusFd), subPath});

        QDBusMessage reply = QDBusConnection::sessionBus().call(msg, QDBus::Block, 30000);
        if (reply.type() != QDBusMessage::ReplyMessage) {
            QDBusConnection::sessionBus().disconnect(kmtpService,
                targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
            if (conn2) {
                QDBusConnection::sessionBus().disconnect(kmtpService,
                    targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                    QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));
            }
            ::close(rawFd);
            ::unlink(localPathBytes.constData());
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("D-Bus call getFileToFileDescriptor failed: %1").arg(reply.errorMessage())}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        const int ret = reply.arguments().value(0).toInt();
        if (ret != 0) {
            QDBusConnection::sessionBus().disconnect(kmtpService,
                targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
            if (conn2) {
                QDBusConnection::sessionBus().disconnect(kmtpService,
                    targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                    QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));
            }
            ::close(rawFd);
            ::unlink(localPathBytes.constData());
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("Failed to start MTP download (code %1)").arg(ret)}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        // Event loop with idle timeout
        QEventLoop loop;
        QObject::connect(&receiver, &MtpTransferReceiver::finished, &loop, &QEventLoop::quit);

        QTimer idleTimer;
        idleTimer.setSingleShot(true);
        QObject::connect(&idleTimer, &QTimer::timeout, &loop, &QEventLoop::quit);
        QObject::connect(&receiver, &MtpTransferReceiver::progressReceived, [&idleTimer]() {
            idleTimer.start(30000);
        });

        idleTimer.start(30000);
        if (!receiver.m_finished) {
            loop.exec();
        }

        QDBusConnection::sessionBus().disconnect(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
            QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
        if (conn2) {
            QDBusConnection::sessionBus().disconnect(kmtpService,
                targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));
        }

        const bool flushed = !receiver.m_finished || receiver.m_result != 0 || ::fsync(rawFd) == 0;
        ::close(rawFd);
        if (!flushed) { ::unlink(localPathBytes.constData()); return mtpError(Mtp::tr("Could not flush downloaded file")); }

        if (!receiver.m_finished) {
            ::unlink(localPathBytes.constData());
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Download timed out (no progress for 30s)")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        if (receiver.m_result != 0) {
            ::unlink(localPathBytes.constData());
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Download failed with result %1").arg(receiver.m_result)}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        const QJsonObject res{{QStringLiteral("ok"), true}};
        return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
    } else if (actionStr == QStringLiteral("upload")) {
        const rust::String current = mtp_operation_json(rust::Str("stat"), url, rust::Str(""));
        const QJsonObject targetState = QJsonDocument::fromJson(QByteArray(current.data(), static_cast<qsizetype>(current.size()))).object();
        if (targetState.contains(QStringLiteral("error")) || targetState.value(QStringLiteral("exists")).toBool()) {
            return mtpError(Mtp::tr("Upload target already exists or could not be checked"));
        }

        if (argStr.isEmpty() || !QDir::isAbsolutePath(argStr)) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Local source must be an absolute path")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }
        if (subPath == QStringLiteral("/")) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Destination path must include a filename")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        const QByteArray localPathBytes = argStr.toUtf8();
        const int rawFd = ::open(localPathBytes.constData(), O_RDONLY);
        if (rawFd < 0) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Failed to open local source file")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        MtpTransferReceiver receiver;
        bool conn1 = QDBusConnection::sessionBus().connect(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
            QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
        bool conn2 = QDBusConnection::sessionBus().connect(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
            QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));

        if (!conn1) {
            ::close(rawFd);
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Failed to connect to storage copyFinished signal")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        QDBusUnixFileDescriptor dbusFd(rawFd);
        auto msg = QDBusMessage::createMethodCall(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"), QStringLiteral("sendFileFromFileDescriptor"));
        msg.setArguments({QVariant::fromValue(dbusFd), subPath});

        QDBusMessage reply = QDBusConnection::sessionBus().call(msg, QDBus::Block, 30000);
        if (reply.type() != QDBusMessage::ReplyMessage) {
            QDBusConnection::sessionBus().disconnect(kmtpService,
                targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
            if (conn2) {
                QDBusConnection::sessionBus().disconnect(kmtpService,
                    targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                    QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));
            }
            ::close(rawFd);
            const QJsonObject err{{QStringLiteral("error"), QStringLiteral("D-Bus call sendFileFromFileDescriptor failed: %1").arg(reply.errorMessage())}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        const int ret = reply.arguments().value(0).toInt();
        if (ret != 0) {
            QDBusConnection::sessionBus().disconnect(kmtpService,
                targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
            if (conn2) {
                QDBusConnection::sessionBus().disconnect(kmtpService,
                    targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                    QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));
            }
            ::close(rawFd);
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Failed to start MTP upload (code %1)").arg(ret)}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        // Event loop with idle timeout
        QEventLoop loop;
        QObject::connect(&receiver, &MtpTransferReceiver::finished, &loop, &QEventLoop::quit);

        QTimer idleTimer;
        idleTimer.setSingleShot(true);
        QObject::connect(&idleTimer, &QTimer::timeout, &loop, &QEventLoop::quit);
        QObject::connect(&receiver, &MtpTransferReceiver::progressReceived, [&idleTimer]() {
            idleTimer.start(30000);
        });

        idleTimer.start(30000);
        if (!receiver.m_finished) {
            loop.exec();
        }

        QDBusConnection::sessionBus().disconnect(kmtpService,
            targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
            QStringLiteral("copyFinished"), &receiver, SLOT(onCopyFinished(int)));
        if (conn2) {
            QDBusConnection::sessionBus().disconnect(kmtpService,
                targetStoragePath.path(), QStringLiteral("org.kde.kmtp.Storage"),
                QStringLiteral("copyProgress"), &receiver, SLOT(onCopyProgress(quint64,quint64)));
        }

        ::close(rawFd);

        if (!receiver.m_finished) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Upload timed out (no progress for 30s)")}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        if (receiver.m_result != 0) {
            const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Upload failed with result %1").arg(receiver.m_result)}};
            return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
        }

        const QJsonObject res{{QStringLiteral("ok"), true}};
        return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
    } else {
        const QJsonObject err{{QStringLiteral("error"), Mtp::tr("Unknown action: %1").arg(actionStr)}};
        return toRust(QString::fromUtf8(QJsonDocument(err).toJson(QJsonDocument::Compact)));
    }
}

namespace {

constexpr int kUdisksListTimeoutMs = 5000;
constexpr int kUdisksActionTimeoutMs = 25000;
constexpr int kUdisksFormatTimeoutMs = 600000;

QString udisksServiceName()
{
    return QStringLiteral("org.freedesktop.UDisks2");
}

QString udisksBlockObjectPath(const QString &device)
{
    const QString base = QFileInfo(device).fileName();
    const QByteArray utf8 = base.toUtf8();
    QString escaped;
    escaped.reserve(utf8.size() * 2);
    for (unsigned char c : utf8) {
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))
            escaped.append(QLatin1Char(static_cast<char>(c)));
        else
            escaped.append(QStringLiteral("_%1").arg(static_cast<uint>(c), 2, 16, QLatin1Char('0')));
    }
    return QStringLiteral("/org/freedesktop/UDisks2/block_devices/") + escaped;
}

QString udisksStripNulBytes(QByteArray bytes)
{
    while (bytes.endsWith('\0'))
        bytes.chop(1);
    return QString::fromUtf8(bytes);
}

QString udisksDemarshalBytePath(const QVariant &value)
{
    if (!value.isValid())
        return {};
    if (value.userType() == qMetaTypeId<QDBusArgument>()) {
        QByteArray bytes;
        value.value<QDBusArgument>() >> bytes;
        return udisksStripNulBytes(std::move(bytes));
    }
    return udisksStripNulBytes(value.toByteArray());
}

QJsonArray udisksDemarshalBytePathList(const QVariant &value)
{
    QJsonArray out;
    if (!value.isValid())
        return out;
    if (value.userType() == qMetaTypeId<QDBusArgument>()) {
        const QDBusArgument arg = value.value<QDBusArgument>();
        arg.beginArray();
        while (!arg.atEnd()) {
            QByteArray bytes;
            arg >> bytes;
            const QString path = udisksStripNulBytes(std::move(bytes));
            if (!path.isEmpty())
                out.append(path);
        }
        arg.endArray();
        return out;
    }
    for (const QByteArray &bytes : value.value<QList<QByteArray>>()) {
        const QString path = udisksStripNulBytes(bytes);
        if (!path.isEmpty())
            out.append(path);
    }
    return out;
}

QString udisksDemarshalObjectPath(const QVariant &value)
{
    if (!value.isValid())
        return {};
    if (value.userType() == qMetaTypeId<QDBusArgument>()) {
        QDBusObjectPath path;
        value.value<QDBusArgument>() >> path;
        return path.path();
    }
    if (value.canConvert<QDBusObjectPath>())
        return value.value<QDBusObjectPath>().path();
    return value.toString();
}

QString udisksUnescapeObjectDevice(const QString &objPath)
{
    const QLatin1String prefix("/org/freedesktop/UDisks2/block_devices/");
    if (!objPath.startsWith(prefix))
        return {};
    const QByteArray encoded = objPath.mid(prefix.size()).toUtf8();
    QByteArray out;
    out.reserve(encoded.size());
    auto hexVal = [](char c) -> int {
        if (c >= '0' && c <= '9')
            return c - '0';
        if (c >= 'a' && c <= 'f')
            return 10 + (c - 'a');
        if (c >= 'A' && c <= 'F')
            return 10 + (c - 'A');
        return -1;
    };
    for (qsizetype i = 0; i < encoded.size(); ++i) {
        if (encoded[i] == '_' && i + 2 < encoded.size()) {
            const int hi = hexVal(encoded[i + 1]);
            const int lo = hexVal(encoded[i + 2]);
            if (hi >= 0 && lo >= 0) {
                out.append(static_cast<char>((hi << 4) | lo));
                i += 2;
                continue;
            }
        }
        out.append(encoded[i]);
    }
    return out.isEmpty() ? QString() : (QStringLiteral("/dev/") + QString::fromUtf8(out));
}

QVariant udisksUnwrapReplyVariant(const QDBusMessage &reply)
{
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty())
        return {};
    QVariant val = reply.arguments().constFirst();
    if (val.canConvert<QDBusVariant>())
        val = val.value<QDBusVariant>().variant();
    return val;
}

bool udisksIsServiceMissing(const QDBusMessage &reply)
{
    const QString errName = reply.errorName();
    return errName == QLatin1String("org.freedesktop.DBus.Error.ServiceUnknown")
        || errName == QLatin1String("org.freedesktop.DBus.Error.NameHasNoOwner")
        || errName == QLatin1String("org.freedesktop.DBus.Error.Disconnected");
}

rust::String udisksErrorJson(const QString &message, bool missing)
{
    const QJsonObject obj{
        {QStringLiteral("error"), message},
        {QStringLiteral("missing"), missing},
    };
    return toRust(QString::fromUtf8(QJsonDocument(obj).toJson(QJsonDocument::Compact)));
}

rust::String udisksReplyErrorJson(const QDBusMessage &reply)
{
    return udisksErrorJson(reply.errorMessage().trimmed(), udisksIsServiceMissing(reply));
}

bool udisksSupportsTakeOwnership(const QString &fsType)
{
    return fsType == QLatin1String("ext4")
        || fsType == QLatin1String("btrfs")
        || fsType == QLatin1String("xfs")
        || fsType == QLatin1String("f2fs");
}

QVariantMap udisksBuildFormatOptions(const QString &fsType, const QString &label, bool erase,
                                     bool updatePartitionType)
{
    QVariantMap options;
    if (!label.isEmpty())
        options.insert(QStringLiteral("label"), label);
    if (erase)
        options.insert(QStringLiteral("erase"), QStringLiteral("zero"));
    if (updatePartitionType)
        options.insert(QStringLiteral("update-partition-type"), true);
    if (udisksSupportsTakeOwnership(fsType))
        options.insert(QStringLiteral("take-ownership"), true);
    return options;
}

} // namespace

rust::String udisks_list_objects_json()
{
    if (!QCoreApplication::instance())
        return udisksErrorJson(QString(), true);
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected())
        return udisksErrorJson(QString(), true);

    const QDBusMessage msg = QDBusMessage::createMethodCall(
        udisksServiceName(), QStringLiteral("/org/freedesktop/UDisks2"),
        QStringLiteral("org.freedesktop.DBus.ObjectManager"), QStringLiteral("GetManagedObjects"));
    const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksListTimeoutMs);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty())
        return udisksReplyErrorJson(reply);

    const QVariant first = reply.arguments().constFirst();
    if (first.userType() != qMetaTypeId<QDBusArgument>())
        return udisksErrorJson(QString(), false);

    QJsonArray blocks;
    QJsonObject drives;
    const QDBusArgument rootArg = first.value<QDBusArgument>();
    rootArg.beginMap();
    while (!rootArg.atEnd()) {
        rootArg.beginMapEntry();
        QDBusObjectPath objPath;
        rootArg >> objPath;

        QMap<QString, QVariantMap> ifaces;
        rootArg.beginMap();
        while (!rootArg.atEnd()) {
            rootArg.beginMapEntry();
            QString ifaceName;
            QVariantMap props;
            rootArg >> ifaceName >> props;
            ifaces.insert(ifaceName, std::move(props));
            rootArg.endMapEntry();
        }
        rootArg.endMap();
        rootArg.endMapEntry();

        const QString pathStr = objPath.path();
        const auto driveIt = ifaces.constFind(QStringLiteral("org.freedesktop.UDisks2.Drive"));
        if (driveIt != ifaces.constEnd()) {
            const QVariantMap &p = driveIt.value();
            drives.insert(pathStr, QJsonObject{
                {QStringLiteral("object_path"), pathStr},
                {QStringLiteral("model"), p.value(QStringLiteral("Model")).toString()},
                {QStringLiteral("connection_bus"), p.value(QStringLiteral("ConnectionBus")).toString()},
                {QStringLiteral("removable"), p.value(QStringLiteral("Removable")).toBool()},
                {QStringLiteral("media_removable"), p.value(QStringLiteral("MediaRemovable")).toBool()},
                {QStringLiteral("ejectable"), p.value(QStringLiteral("Ejectable")).toBool()},
            });
        }

        const auto blockIt = ifaces.constFind(QStringLiteral("org.freedesktop.UDisks2.Block"));
        if (blockIt != ifaces.constEnd()) {
            const QVariantMap &p = blockIt.value();
            QString partitionTablePath;
            const auto partIt = ifaces.constFind(QStringLiteral("org.freedesktop.UDisks2.Partition"));
            if (partIt != ifaces.constEnd())
                partitionTablePath = udisksDemarshalObjectPath(partIt.value().value(QStringLiteral("Table")));

            bool hasFilesystem = false;
            QJsonArray mountPoints;
            const auto fsIt = ifaces.constFind(QStringLiteral("org.freedesktop.UDisks2.Filesystem"));
            if (fsIt != ifaces.constEnd()) {
                hasFilesystem = true;
                mountPoints = udisksDemarshalBytePathList(fsIt.value().value(QStringLiteral("MountPoints")));
            }

            bool hasEncrypted = false;
            QString cleartextPath;
            const auto encIt = ifaces.constFind(QStringLiteral("org.freedesktop.UDisks2.Encrypted"));
            if (encIt != ifaces.constEnd()) {
                hasEncrypted = true;
                cleartextPath = udisksDemarshalObjectPath(encIt.value().value(QStringLiteral("CleartextDevice")));
            }

            blocks.append(QJsonObject{
                {QStringLiteral("object_path"), pathStr},
                {QStringLiteral("device"), udisksDemarshalBytePath(p.value(QStringLiteral("Device")))},
                {QStringLiteral("drive_path"), udisksDemarshalObjectPath(p.value(QStringLiteral("Drive")))},
                {QStringLiteral("partition_table_path"), partitionTablePath},
                {QStringLiteral("crypto_backing_path"), udisksDemarshalObjectPath(p.value(QStringLiteral("CryptoBackingDevice")))},
                {QStringLiteral("cleartext_path"), cleartextPath},
                {QStringLiteral("id_label"), p.value(QStringLiteral("IdLabel")).toString()},
                {QStringLiteral("id_type"), p.value(QStringLiteral("IdType")).toString()},
                {QStringLiteral("id_usage"), p.value(QStringLiteral("IdUsage")).toString()},
                {QStringLiteral("size"), static_cast<qint64>(p.value(QStringLiteral("Size")).toULongLong())},
                {QStringLiteral("is_loop"), ifaces.contains(QStringLiteral("org.freedesktop.UDisks2.Loop"))},
                {QStringLiteral("has_partition_table"), ifaces.contains(QStringLiteral("org.freedesktop.UDisks2.PartitionTable"))},
                {QStringLiteral("has_filesystem"), hasFilesystem},
                {QStringLiteral("has_encrypted"), hasEncrypted},
                {QStringLiteral("mount_points"), mountPoints},
            });
        }
    }
    rootArg.endMap();

    const QJsonObject out{
        {QStringLiteral("blocks"), blocks},
        {QStringLiteral("drives"), drives},
    };
    return toRust(QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)));
}

rust::String udisks_action_json(rust::Str action, rust::Str device, rust::Str argument)
{
    const QString dev = toQString(device);
    if (!dev.startsWith(QLatin1String("/dev/")))
        return udisksErrorJson(QStringLiteral("invalid block device"), false);
    if (!QCoreApplication::instance())
        return udisksErrorJson(QString(), true);
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected())
        return udisksErrorJson(QString(), true);

    const QString act = toQString(action);
    const QString objPath = udisksBlockObjectPath(dev);

    if (act == QLatin1String("mount")) {
        QDBusMessage msg = QDBusMessage::createMethodCall(
            udisksServiceName(), objPath,
            QStringLiteral("org.freedesktop.UDisks2.Filesystem"), QStringLiteral("Mount"));
        msg << QVariantMap{};
        const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksActionTimeoutMs);
        if (reply.type() != QDBusMessage::ReplyMessage)
            return udisksReplyErrorJson(reply);
        const QString mp = reply.arguments().isEmpty() ? QString() : reply.arguments().constFirst().toString();
        const QJsonObject res{{QStringLiteral("ok"), true}, {QStringLiteral("mount_point"), mp}};
        return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
    }
    if (act == QLatin1String("unmount")) {
        QDBusMessage msg = QDBusMessage::createMethodCall(
            udisksServiceName(), objPath,
            QStringLiteral("org.freedesktop.UDisks2.Filesystem"), QStringLiteral("Unmount"));
        msg << QVariantMap{};
        const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksActionTimeoutMs);
        if (reply.type() != QDBusMessage::ReplyMessage)
            return udisksReplyErrorJson(reply);
        return toRust(QStringLiteral("{\"ok\":true}"));
    }
    if (act == QLatin1String("power_off")) {
        QDBusMessage propMsg = QDBusMessage::createMethodCall(
            udisksServiceName(), objPath,
            QStringLiteral("org.freedesktop.DBus.Properties"), QStringLiteral("Get"));
        propMsg << QStringLiteral("org.freedesktop.UDisks2.Block") << QStringLiteral("Drive");
        const QDBusMessage propReply = bus.call(propMsg, QDBus::Block, kUdisksListTimeoutMs);
        if (propReply.type() != QDBusMessage::ReplyMessage)
            return udisksReplyErrorJson(propReply);
        const QString drivePath = udisksDemarshalObjectPath(udisksUnwrapReplyVariant(propReply));
        if (drivePath.isEmpty() || drivePath == QLatin1String("/"))
            return udisksErrorJson(QString(), false);
        QDBusMessage msg = QDBusMessage::createMethodCall(
            udisksServiceName(), drivePath,
            QStringLiteral("org.freedesktop.UDisks2.Drive"), QStringLiteral("PowerOff"));
        msg << QVariantMap{};
        const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksActionTimeoutMs);
        if (reply.type() != QDBusMessage::ReplyMessage)
            return udisksReplyErrorJson(reply);
        return toRust(QStringLiteral("{\"ok\":true}"));
    }
    if (act == QLatin1String("unlock")) {
        QDBusMessage msg = QDBusMessage::createMethodCall(
            udisksServiceName(), objPath,
            QStringLiteral("org.freedesktop.UDisks2.Encrypted"), QStringLiteral("Unlock"));
        msg << toQString(argument) << QVariantMap{};
        const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksActionTimeoutMs);
        if (reply.type() != QDBusMessage::ReplyMessage)
            return udisksReplyErrorJson(reply);
        const QString clearObj =
            reply.arguments().isEmpty() ? QString() : udisksDemarshalObjectPath(reply.arguments().constFirst());
        if (clearObj.isEmpty() || clearObj == QLatin1String("/"))
            return udisksErrorJson(QString(), false);
        QDBusMessage devMsg = QDBusMessage::createMethodCall(
            udisksServiceName(), clearObj,
            QStringLiteral("org.freedesktop.DBus.Properties"), QStringLiteral("Get"));
        devMsg << QStringLiteral("org.freedesktop.UDisks2.Block") << QStringLiteral("Device");
        const QDBusMessage devReply = bus.call(devMsg, QDBus::Block, kUdisksListTimeoutMs);
        QString devPath = udisksDemarshalBytePath(udisksUnwrapReplyVariant(devReply));
        if (devPath.isEmpty())
            devPath = udisksUnescapeObjectDevice(clearObj);
        const QJsonObject res{{QStringLiteral("ok"), true}, {QStringLiteral("device"), devPath}};
        return toRust(QString::fromUtf8(QJsonDocument(res).toJson(QJsonDocument::Compact)));
    }
    if (act == QLatin1String("lock")) {
        QDBusMessage msg = QDBusMessage::createMethodCall(
            udisksServiceName(), objPath,
            QStringLiteral("org.freedesktop.UDisks2.Encrypted"), QStringLiteral("Lock"));
        msg << QVariantMap{};
        const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksActionTimeoutMs);
        if (reply.type() != QDBusMessage::ReplyMessage)
            return udisksReplyErrorJson(reply);
        return toRust(QStringLiteral("{\"ok\":true}"));
    }
    if (act == QLatin1String("set_label")) {
        QDBusMessage msg = QDBusMessage::createMethodCall(
            udisksServiceName(), objPath,
            QStringLiteral("org.freedesktop.UDisks2.Filesystem"), QStringLiteral("SetLabel"));
        msg << toQString(argument) << QVariantMap{};
        const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksActionTimeoutMs);
        if (reply.type() != QDBusMessage::ReplyMessage)
            return udisksReplyErrorJson(reply);
        return toRust(QStringLiteral("{\"ok\":true}"));
    }
    return udisksErrorJson(QStringLiteral("unknown action"), false);
}

rust::String udisks_format_block_json(rust::Str device, rust::Str fs_type, rust::Str label,
                                      bool erase, bool update_partition_type)
{
    const QString dev = toQString(device);
    if (!dev.startsWith(QLatin1String("/dev/")))
        return udisksErrorJson(QStringLiteral("invalid block device"), false);
    if (!QCoreApplication::instance())
        return udisksErrorJson(QString(), true);
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected())
        return udisksErrorJson(QString(), true);

    const QString fsType = toQString(fs_type);
    QDBusMessage msg = QDBusMessage::createMethodCall(
        udisksServiceName(), udisksBlockObjectPath(dev),
        QStringLiteral("org.freedesktop.UDisks2.Block"), QStringLiteral("Format"));
    msg << fsType << udisksBuildFormatOptions(fsType, toQString(label), erase, update_partition_type);
    const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksFormatTimeoutMs);
    if (reply.type() != QDBusMessage::ReplyMessage)
        return udisksReplyErrorJson(reply);
    return toRust(QStringLiteral("{\"ok\":true}"));
}

rust::String udisks_create_partition_and_format_json(rust::Str disk, uint64_t offset, uint64_t size,
                                                     rust::Str name, rust::Str fs_type,
                                                     rust::Str label)
{
    const QString dev = toQString(disk);
    if (!dev.startsWith(QLatin1String("/dev/")))
        return udisksErrorJson(QStringLiteral("invalid block device"), false);
    if (!QCoreApplication::instance())
        return udisksErrorJson(QString(), true);
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected())
        return udisksErrorJson(QString(), true);

    const QString fsType = toQString(fs_type);
    QDBusMessage msg = QDBusMessage::createMethodCall(
        udisksServiceName(), udisksBlockObjectPath(dev),
        QStringLiteral("org.freedesktop.UDisks2.PartitionTable"), QStringLiteral("CreatePartitionAndFormat"));
    msg << static_cast<quint64>(offset)
        << static_cast<quint64>(size)
        << QString()
        << toQString(name)
        << QVariantMap{}
        << fsType
        << udisksBuildFormatOptions(fsType, toQString(label), false, false);
    const QDBusMessage reply = bus.call(msg, QDBus::Block, kUdisksFormatTimeoutMs);
    if (reply.type() != QDBusMessage::ReplyMessage)
        return udisksReplyErrorJson(reply);
    return toRust(QStringLiteral("{\"ok\":true}"));
}

bool verify_m3shapes()
{
    constexpr int kShapeCount = 35;
    for (int i = 0; i < kShapeCount; ++i) {
        const auto &poly = m3shapes::MaterialShapes::get(static_cast<m3shapes::ShapeType>(i));
        if (poly.cubics().empty())
            return false;
        const auto bounds = poly.calculateBounds(false);
        if (bounds[0] < -0.05f || bounds[1] < -0.05f || bounds[2] > 1.05f || bounds[3] > 1.05f)
            return false;
        if ((bounds[2] - bounds[0]) < 0.2f || (bounds[3] - bounds[1]) < 0.2f)
            return false;
    }

    const auto &cookie9 = m3shapes::MaterialShapes::get(m3shapes::ShapeType::Cookie9Sided);
    const auto &clover4 = m3shapes::MaterialShapes::get(m3shapes::ShapeType::Clover4Leaf);
    const m3shapes::Morph morph(cookie9, clover4);
    for (float p : {0.0f, 0.25f, 0.5f, 0.75f, 1.0f}) {
        const auto cubics = morph.asCubics(p);
        if (cubics.empty())
            return false;
    }
    return true;
}

void cancel_thumbnails_for_dir(rust::Str dir)
{
    ThumbnailProvider::cancelDirectory(std::string_view(dir.data(), dir.size()));
}

} // namespace loaf
