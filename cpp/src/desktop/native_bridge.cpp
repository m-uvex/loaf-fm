#include "native_bridge.hpp"

#include "../core/settings_store.hpp"
#include "portal_service.hpp"

#include "qclipboard.h"
#include "qcoreapplication.h"
#include "qcryptographichash.h"
#include "qdbusabstractadaptor.h"
#include "qdbusconnection.h"
#include "qdbusmessage.h"
#include "qfile.h"
#include "qfileinfo.h"
#include "qfont.h"
#include "qfontdatabase.h"
#include "qguiapplication.h"
#include "qhash.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qlocale.h"
#include "qmimedata.h"
#include "qqmlapplicationengine.h"
#include "qqmlengine.h"
#include "qquickwindow.h"
#include "qthreadpool.h"
#include "qtranslator.h"
#include "qurl.h"

#include <QtConcurrent/qtconcurrentrun.h>
#include <cmath>
#include <unistd.h>

namespace loaf {

    namespace {

        constexpr const char* kServiceName    = "io.github.m_uvex.Loaf";
        constexpr const char* kObjectPath     = "/io/github/m_uvex/Loaf";
        constexpr const char* kInterfaceName  = "io.github.m_uvex.Loaf";
        constexpr const char* kFileManagerSvc = "org.freedesktop.FileManager1";
        constexpr const char* kFileManagerObj = "/org/freedesktop/FileManager1";

        QString               gPendingLanguage;
        QTranslator*          gTranslator  = nullptr;
        bool                  gAlphaBuffer = false;

        class CLoafAppAdaptor : public QDBusAbstractAdaptor {
            Q_OBJECT
            Q_CLASSINFO("D-Bus Interface", "io.github.m_uvex.Loaf")

          public:
            explicit CLoafAppAdaptor(CNativeBridge* parent) : QDBusAbstractAdaptor(parent), mBridge(parent) {}

          public slots:
            void Open(const QStringList& paths, const QString& mode) {
                mBridge->queueOpen(paths, mode);
            }

          private:
            CNativeBridge* mBridge = nullptr;
        };

        class CFileManager1Adaptor : public QDBusAbstractAdaptor {
            Q_OBJECT
            Q_CLASSINFO("D-Bus Interface", "org.freedesktop.FileManager1")

          public:
            explicit CFileManager1Adaptor(CNativeBridge* parent) : QDBusAbstractAdaptor(parent), mBridge(parent) {}

          public slots:
            void ShowFolders(const QStringList& uris, const QString& startupId) {
                (void)startupId;
                mBridge->queueOpen(uris, QStringLiteral("tab"));
            }

            void ShowItems(const QStringList& uris, const QString& startupId) {
                (void)startupId;
                mBridge->queueOpen(uris, QStringLiteral("select"));
            }

            void ShowItemProperties(const QStringList& uris, const QString& startupId) {
                (void)startupId;
                mBridge->queueOpen(uris, QStringLiteral("properties"));
            }

          private:
            CNativeBridge* mBridge = nullptr;
        };

        bool loadTranslatorForLanguage(const QString& language) {
            if (!QCoreApplication::instance())
                return false;
            if (gTranslator) {
                QCoreApplication::removeTranslator(gTranslator);
                delete gTranslator;
                gTranslator = nullptr;
            }
            const QString lang = language.trimmed();
            QStringList   candidates;
            if (!lang.isEmpty()) {
                candidates << lang;
                const qsizetype sep = lang.indexOf(QLatin1Char('_'));
                if (sep > 0)
                    candidates << lang.left(sep);
            } else {
                const QLocale sys = QLocale::system();
                candidates << sys.name();
                for (const QString& ui : sys.uiLanguages())
                    candidates << ui.trimmed().replace(QLatin1Char('-'), QLatin1Char('_'));
            }

            auto* translator = new QTranslator(QCoreApplication::instance());
            for (const QString& code : candidates) {
                if (translator->load(QStringLiteral(":/i18n/loaf_%1.qm").arg(code))) {
                    QCoreApplication::installTranslator(translator);
                    gTranslator = translator;
                    return true;
                }
            }
            delete translator;
            return false;
        }

    } // namespace

    CNativeBridge::CNativeBridge(QObject* parent) : QObject(parent), mIsAdmin(::geteuid() == 0), mAlphaBuffer(gAlphaBuffer) {
        if (auto* clipboard = QGuiApplication::clipboard()) {
            connect(clipboard, &QClipboard::dataChanged, this, [this]() {
                mClipboardCached = false;
                emit clipboardChanged();
            });
        }
    }

    CNativeBridge* CNativeBridge::instance() {
        static CNativeBridge* sInstance = []() {
            auto* obj = new CNativeBridge(nullptr);
            QQmlEngine::setObjectOwnership(obj, QQmlEngine::CppOwnership);
            return obj;
        }();
        return sInstance;
    }

    CNativeBridge* CNativeBridge::create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
        (void)qmlEngine;
        (void)jsEngine;
        return instance();
    }

    void CNativeBridge::configureStartup(const QStringList& initialPaths, const QString& mode, QQmlApplicationEngine* engine) {
        mEngine       = engine;
        mStartupMode  = mode;
        mPortalOnly   = mode.split(QLatin1Char(',')).contains(QLatin1StringView("portal"));
        mPendingPaths = initialPaths;
        mPendingMode  = mode;
        mAlphaBuffer  = gAlphaBuffer;

        loadTranslatorForLanguage(gPendingLanguage);

        const bool      noDbusService = mode.split(QLatin1Char(',')).contains(QLatin1StringView("new-window"));
        QDBusConnection bus           = QDBusConnection::sessionBus();
        if (!noDbusService && bus.isConnected()) {
            new CLoafAppAdaptor(this);
            new CFileManager1Adaptor(this);
            bus.registerObject(QString::fromLatin1(kObjectPath), this);
            bus.registerService(QString::fromLatin1(kServiceName));
            bus.registerObject(QString::fromLatin1(kFileManagerObj), this);
            bus.registerService(QString::fromLatin1(kFileManagerSvc));
            if (mPortal == nullptr) {
                mPortal = new CPortalService(this);
                mPortal->setPortalOnly(mPortalOnly);
                QObject::connect(mPortal, &CPortalService::pickerRequested, this, &CNativeBridge::pickerRequested);
                QObject::connect(mPortal, &CPortalService::pickerDismissed, this, &CNativeBridge::pickerDismissed);
                (void)mPortal->registerService();
            }
        }

        if (bus.isConnected()) {
            bus.connect(QStringLiteral("org.kde.kmtpd5"), QStringLiteral("/modules/kmtpd"), QStringLiteral("org.kde.kmtp.Daemon"), QStringLiteral("devicesChanged"), this,
                        SIGNAL(mtpDevicesChanged()));
        }
    }

    bool CNativeBridge::forwardToRunningInstance(const QStringList& paths, const QString& mode) {
        QDBusConnection bus = QDBusConnection::sessionBus();
        if (!bus.isConnected())
            return false;
        QDBusMessage call =
            QDBusMessage::createMethodCall(QString::fromLatin1(kServiceName), QString::fromLatin1(kObjectPath), QString::fromLatin1(kInterfaceName), QStringLiteral("Open"));
        call << paths << mode;
        const QDBusMessage reply = bus.call(call, QDBus::Block, 1500);
        return reply.type() == QDBusMessage::ReplyMessage;
    }

    void CNativeBridge::setApplicationIdentity(const QString& version, const QString& windowClass) {
        QCoreApplication::setApplicationName(QStringLiteral("Loaf"));
        QCoreApplication::setApplicationVersion(version);
        QGuiApplication::setDesktopFileName(windowClass.isEmpty() ? QStringLiteral("loaf") : windowClass);

        const std::string bgOpacityStr = CSettingsStore::getOr("backgroundOpacity", "1.0");
        bool              ok           = false;
        const double      bgOpacity    = QString::fromStdString(bgOpacityStr).toDouble(&ok);
        gAlphaBuffer                   = ok && std::isfinite(bgOpacity) && bgOpacity < 0.999;
        if (gAlphaBuffer)
            QQuickWindow::setDefaultAlphaBuffer(true);
    }

    void CNativeBridge::setApplicationLanguage(const QString& language) {
        gPendingLanguage = language.trimmed();
    }

    bool CNativeBridge::applyLanguage(const QString& language, QQmlApplicationEngine* engine) {
        gPendingLanguage = language.trimmed();
        const bool ok    = loadTranslatorForLanguage(gPendingLanguage);
        if (engine)
            engine->retranslate();
        return ok;
    }

    QString CNativeBridge::languagesJson() {
        QFile file(QStringLiteral(":/loaf/settings/languages.json"));
        if (!file.open(QIODevice::ReadOnly))
            return QStringLiteral("[]");
        const QJsonDocument doc = QJsonDocument::fromJson(file.readAll());
        if (!doc.isArray())
            return QStringLiteral("[]");

        QJsonArray available;
        for (const QJsonValue& val : doc.array()) {
            const QJsonObject obj  = val.toObject();
            const QString     code = obj.value(QStringLiteral("code")).toString();
            if (code.isEmpty() || QFile::exists(QStringLiteral(":/i18n/loaf_%1.qm").arg(code)))
                available.append(obj);
        }
        return QString::fromUtf8(QJsonDocument(available).toJson(QJsonDocument::Compact));
    }

    void CNativeBridge::setScrollStrength(double value) {
        if (std::abs(mScrollStrength - value) < 1e-6)
            return;
        mScrollStrength = value;
        emit scrollStrengthChanged();
    }

    void CNativeBridge::setAnimate(bool value) {
        if (mAnimate == value)
            return;
        mAnimate = value;
        emit animateChanged();
    }

    QVariantMap CNativeBridge::takePendingOpen() {
        QVariantMap out;
        out.insert(QStringLiteral("paths"), mPendingPaths);
        out.insert(QStringLiteral("mode"), mPendingMode);
        mPendingPaths.clear();
        mPendingMode.clear();
        return out;
    }

    void CNativeBridge::queueOpen(const QStringList& paths, const QString& mode) {
        mPendingPaths = paths;
        mPendingMode  = mode;
        emit openRequested(paths, mode);
    }

    void CNativeBridge::setClipboardFiles(const QStringList& paths, bool cut) {
        auto* clipboard = QGuiApplication::clipboard();
        if (!clipboard)
            return;

        auto*       mime = new QMimeData();
        QList<QUrl> urls;
        QByteArray  gnomePayload = cut ? QByteArray("cut\n") : QByteArray("copy\n");
        QByteArray  loafPayload  = cut ? QByteArray("cut\n") : QByteArray("copy\n");
        QStringList plainLines;

        for (const QString& p : paths) {
            loafPayload.append(p.toUtf8()).append('\n');
            plainLines.append(p);
            if (!p.startsWith(QLatin1StringView("mtp://"))) {
                const QUrl u = QUrl::fromLocalFile(p);
                urls.append(u);
                gnomePayload.append(u.toEncoded()).append('\n');
            }
        }

        mime->setData(QStringLiteral("application/x-loaf-files"), loafPayload);
        if (!urls.isEmpty()) {
            mime->setUrls(urls);
            mime->setData(QStringLiteral("x-special/gnome-copied-files"), gnomePayload);
            mime->setData(QStringLiteral("application/x-kde-cutselection"), cut ? QByteArray("1") : QByteArray("0"));
        }
        mime->setText(plainLines.join(QLatin1Char('\n')));
        clipboard->setMimeData(mime);
        mClipboardCached = false;
    }

    void CNativeBridge::refreshClipboardCache() {
        mClipboardCache.clear();
        mClipboardCache.insert(QStringLiteral("paths"), QStringList{});
        mClipboardCache.insert(QStringLiteral("cut"), false);
        mClipboardCached = true;

        const auto* clipboard = QGuiApplication::clipboard();
        if (!clipboard)
            return;
        const QMimeData* mime = clipboard->mimeData();
        if (!mime)
            return;

        if (mime->hasFormat(QStringLiteral("application/x-loaf-files"))) {
            const QStringList lines = QString::fromUtf8(mime->data(QStringLiteral("application/x-loaf-files"))).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
            if (!lines.isEmpty()) {
                const bool  cut = lines.first() == QLatin1StringView("cut");
                QStringList paths(lines.begin() + 1, lines.end());
                mClipboardCache.insert(QStringLiteral("paths"), paths);
                mClipboardCache.insert(QStringLiteral("cut"), cut);
                return;
            }
        }

        if (mime->hasFormat(QStringLiteral("x-special/gnome-copied-files"))) {
            const QStringList lines = QString::fromUtf8(mime->data(QStringLiteral("x-special/gnome-copied-files"))).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
            if (!lines.isEmpty()) {
                const bool  cut = lines.first() == QLatin1StringView("cut");
                QStringList paths;
                for (qsizetype i = 1; i < lines.size(); ++i) {
                    const QUrl u(lines.at(i));
                    if (u.isLocalFile())
                        paths.append(u.toLocalFile());
                }
                mClipboardCache.insert(QStringLiteral("paths"), paths);
                mClipboardCache.insert(QStringLiteral("cut"), cut);
                return;
            }
        }

        if (mime->hasUrls()) {
            QStringList paths;
            for (const QUrl& u : mime->urls()) {
                if (u.isLocalFile())
                    paths.append(u.toLocalFile());
            }
            const bool cut = mime->data(QStringLiteral("application/x-kde-cutselection")) == QByteArray("1");
            mClipboardCache.insert(QStringLiteral("paths"), paths);
            mClipboardCache.insert(QStringLiteral("cut"), cut);
        }
    }

    QVariantMap CNativeBridge::clipboardFiles() {
        if (!mClipboardCached)
            refreshClipboardCache();
        return mClipboardCache;
    }

    bool CNativeBridge::clipboardHasFiles() {
        if (!mClipboardCached)
            refreshClipboardCache();
        return !mClipboardCache.value(QStringLiteral("paths")).toStringList().isEmpty();
    }

    void CNativeBridge::setClipboardText(const QString& text) {
        if (auto* clipboard = QGuiApplication::clipboard())
            clipboard->setText(text);
    }

    void CNativeBridge::clearClipboardIfOurs() {
        auto* clipboard = QGuiApplication::clipboard();
        if (!clipboard)
            return;
        const QMimeData* mime = clipboard->mimeData();
        if (mime && mime->hasFormat(QStringLiteral("application/x-loaf-files")))
            clipboard->clear();
    }

    QString CNativeBridge::mimeType(const QString& path) const {
        return mMimeDb.mimeTypeForFile(path).name();
    }

    QString CNativeBridge::mimeComment(const QString& path) const {
        return mMimeDb.mimeTypeForFile(path).comment();
    }

    bool CNativeBridge::fileExists(const QString& path) const {
        return QFileInfo::exists(path);
    }

    bool CNativeBridge::isDirectory(const QString& path) const {
        return QFileInfo(path).isDir();
    }

    bool CNativeBridge::isWritable(const QString& path) const {
        return QFileInfo(path).isWritable();
    }

    QString CNativeBridge::systemFontFamily() const {
        return QFontDatabase::systemFont(QFontDatabase::GeneralFont).family();
    }

    void CNativeBridge::setApplicationFont(const QString& family, double factor) {
        QFont font = QFontDatabase::systemFont(QFontDatabase::GeneralFont);
        if (!family.isEmpty())
            font.setFamily(family);
        if (factor > 0.0 && font.pointSizeF() > 0.0)
            font.setPointSizeF(font.pointSizeF() * std::clamp(factor, 0.8, 1.6));
        QGuiApplication::setFont(font);
    }

    QStringList CNativeBridge::systemFontFamilies() const {
        return QFontDatabase::families();
    }

    QStringList CNativeBridge::monospaceFontFamilies() const {
        QStringList out;
        for (const QString& fam : QFontDatabase::families()) {
            if (QFontDatabase::isFixedPitch(fam))
                out.append(fam);
        }
        return out;
    }

    void CNativeBridge::computeChecksums(const QString& path) {
        (void)QtConcurrent::run(QThreadPool::globalInstance(), [this, path]() {
            QFile file(path);
            if (!file.open(QIODevice::ReadOnly)) {
                const QString err = file.errorString();
                QMetaObject::invokeMethod(this, [this, path, err]() { emit checksumsReady(path, QString{}, QString{}, err); }, Qt::QueuedConnection);
                return;
            }
            QCryptographicHash md5(QCryptographicHash::Md5);
            QCryptographicHash sha256(QCryptographicHash::Sha256);
            QByteArray         buf(64 * 1024, Qt::Uninitialized);
            while (!file.atEnd()) {
                const qint64 n = file.read(buf.data(), buf.size());
                if (n <= 0)
                    break;
                const QByteArrayView chunk(buf.constData(), n);
                md5.addData(chunk);
                sha256.addData(chunk);
            }
            const QString md5Hex    = QString::fromLatin1(md5.result().toHex());
            const QString sha256Hex = QString::fromLatin1(sha256.result().toHex());
            QMetaObject::invokeMethod(this, [this, path, md5Hex, sha256Hex]() { emit checksumsReady(path, md5Hex, sha256Hex, QString{}); }, Qt::QueuedConnection);
        });
    }

    void CNativeBridge::cancelScrollAnimation() {}

    int  CNativeBridge::dropButtons() const {
        return static_cast<int>(QGuiApplication::mouseButtons());
    }

    int CNativeBridge::dropModifiers() const {
        return static_cast<int>(QGuiApplication::keyboardModifiers());
    }

    void CNativeBridge::setPickerTransient(QObject* window, const QString& parentWindow, bool modal) {
        Q_UNUSED(parentWindow);
        if (auto* w = qobject_cast<QWindow*>(window)) {
            if (modal)
                w->setModality(Qt::ApplicationModal);
        }
    }

    void CNativeBridge::respondPicker(const QString& handle, uint code, const QString& resultsJson) {
        if (mPortal != nullptr)
            mPortal->respond(handle, code, resultsJson);
    }

    namespace {

        struct SPhosphorGlyphCache {
            QHash<QString, QString> map;
            QStringList             sortedNames;
        };

        const SPhosphorGlyphCache& phosphorGlyphCache() {
            static const SPhosphorGlyphCache cache = []() {
                SPhosphorGlyphCache c;
                QFile               f(QStringLiteral(":/loaf/phosphor_glyphs.json"));
                if (!f.open(QIODevice::ReadOnly))
                    return c;
                const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
                if (!doc.isObject())
                    return c;
                const QJsonObject obj = doc.object();
                c.map.reserve(obj.size());
                c.sortedNames.reserve(obj.size());
                for (auto it = obj.constBegin(); it != obj.constEnd(); ++it) {
                    const QString val = it.value().toString();
                    if (!val.isEmpty()) {
                        c.map.insert(it.key(), val);
                        c.sortedNames.append(it.key());
                    }
                }
                c.sortedNames.sort();
                return c;
            }();
            return cache;
        }

    } // namespace

    QString CNativeBridge::phosphorGlyph(const QString& name) const {
        return phosphorGlyphCache().map.value(name);
    }

    QStringList CNativeBridge::phosphorGlyphNames() const {
        return phosphorGlyphCache().sortedNames;
    }

} // namespace loaf

#include "native_bridge.moc"
