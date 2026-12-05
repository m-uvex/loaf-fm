#include "native_bridge.hpp"

#include "../core/settings_store.hpp"
#include "../core/util.hpp"
#include "portal_service.hpp"

#include "qclipboard.h"
#include "qcoreapplication.h"
#include "qcryptographichash.h"
#include "qdbusabstractadaptor.h"
#include "qdbusconnection.h"
#include "qdbusmessage.h"
#include "qelapsedtimer.h"
#include "qevent.h"
#include "qfile.h"
#include "qfileinfo.h"
#include "qfont.h"
#include "qfontdatabase.h"
#include "qguiapplication.h"
#include "qhash.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qlocale.h"
#include "qloggingcategory.h"
#include "qmimedata.h"
#include "qpointer.h"
#include "qqmlapplicationengine.h"
#include "qqmlengine.h"
#include "qquickitem.h"
#include "qquickwindow.h"
#include "qthreadpool.h"
#include "qtimer.h"
#include "qtranslator.h"
#include "qurl.h"

#include "qtconcurrentrun.h"
#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <system_error>
#include <unistd.h>

namespace loaf {

    namespace {

        Q_LOGGING_CATEGORY(lcNative, "loaf.native")

        constexpr const char* kServiceName     = "io.github.m_uvex.Loaf";
        constexpr const char* kObjectPath      = "/io/github/m_uvex/Loaf";
        constexpr const char* kInterfaceName   = "io.github.m_uvex.Loaf";
        constexpr const char* kFileManagerSvc  = "org.freedesktop.FileManager1";
        constexpr const char* kFileManagerObj  = "/org/freedesktop/FileManager1";
        constexpr std::size_t kMaxPendingOpens = 64;

        QString               gPendingLanguage;
        QTranslator*          gTranslator  = nullptr;
        bool                  gAlphaBuffer = false;

        QString               sanitizeOpenMode(const QString& mode) {
            if (mode == QLatin1StringView("tab") || mode == QLatin1StringView("window") || mode == QLatin1StringView("select") || mode == QLatin1StringView("properties") ||
                mode == QLatin1StringView("portal") || mode == QLatin1StringView("mini"))
                return mode;
            return QStringLiteral("tab");
        }

        class CLoafAppAdaptor : public QDBusAbstractAdaptor {
            Q_OBJECT
            Q_CLASSINFO("D-Bus Interface", "io.github.m_uvex.Loaf")

          public:
            explicit CLoafAppAdaptor(QObject* host, CNativeBridge* bridge) : QDBusAbstractAdaptor(host), mBridge(bridge) {}

          public slots:
            void Open(const QStringList& paths, const QString& mode) {
                mBridge->queueOpen(CNativeBridge::decodeOpenPaths(paths), mode);
            }

          private:
            CNativeBridge* mBridge = nullptr;
        };

        class CFileManager1Adaptor : public QDBusAbstractAdaptor {
            Q_OBJECT
            Q_CLASSINFO("D-Bus Interface", "org.freedesktop.FileManager1")

          public:
            explicit CFileManager1Adaptor(QObject* host, CNativeBridge* bridge) : QDBusAbstractAdaptor(host), mBridge(bridge) {}

          public slots:
            void ShowFolders(const QStringList& uris, const QString& startupId) {
                (void)startupId;
                const QStringList decoded = CNativeBridge::decodeOpenPaths(uris);
                if (!decoded.isEmpty())
                    mBridge->queueOpen(decoded, QStringLiteral("tab"));
            }

            void ShowItems(const QStringList& uris, const QString& startupId) {
                (void)startupId;
                const QStringList decoded = CNativeBridge::decodeOpenPaths(uris);
                if (!decoded.isEmpty())
                    mBridge->queueOpen(decoded, QStringLiteral("select"));
            }

            void ShowItemProperties(const QStringList& uris, const QString& startupId) {
                (void)startupId;
                const QStringList decoded = CNativeBridge::decodeOpenPaths(uris);
                if (!decoded.isEmpty())
                    mBridge->queueOpen(decoded, QStringLiteral("properties"));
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

        QQuickItem* findFlickableAt(QQuickWindow* window, const QPointF& scenePos) {
            if (window == nullptr || window->contentItem() == nullptr)
                return nullptr;
            std::function<QQuickItem*(QQuickItem*, const QPointF&)> walk = [&](QQuickItem* item, const QPointF& localPos) -> QQuickItem* {
                if (item == nullptr || !item->isVisible() || !item->isEnabled())
                    return nullptr;
                const QList<QQuickItem*> children = item->childItems();
                for (qsizetype i = children.size() - 1; i >= 0; --i) {
                    QQuickItem* child = children.at(i);
                    if (!child->isVisible())
                        continue;
                    const QPointF mapped = item->mapToItem(child, localPos);
                    if (child->contains(mapped)) {
                        if (QQuickItem* deeper = walk(child, mapped))
                            return deeper;
                    }
                }
                if (item->inherits("QQuickFlickable") && item->property("interactive").toBool()) {
                    const double contentH = item->property("contentHeight").toDouble();
                    if (contentH > item->height() + 1.0)
                        return item;
                }
                return nullptr;
            };
            return walk(window->contentItem(), scenePos);
        }

    } // namespace

    // Application-wide event filter for Space Quick Look hold/tap, Ctrl+Wheel zoom, smooth wheel scrolling,
    // and pre-drop mouse button/modifier capture (for external RMB drop menus).
    class CInputEventFilter : public QObject {
        Q_OBJECT

      public:
        explicit CInputEventFilter(CNativeBridge* bridge) : QObject(bridge), mBridge(bridge), mScrollTimer(new QTimer(this)) {
            mScrollTimer->setInterval(16);
            QObject::connect(mScrollTimer, &QTimer::timeout, this, &CInputEventFilter::stepSmoothScroll);
        }

        void cancelScrollAnimation() {
            mScrollTimer->stop();
            mScrollTarget.clear();
            mTargetY = 0.0;
        }

        [[nodiscard]] int dropButtons() const {
            return mLastDragButtons;
        }

        [[nodiscard]] int dropModifiers() const {
            return mLastDragModifiers;
        }

      protected:
        bool eventFilter(QObject* watched, QEvent* event) override {
            const QEvent::Type type = event->type();

            if (type == QEvent::MouseButtonPress || type == QEvent::MouseMove) {
                const auto* me = static_cast<QMouseEvent*>(event);
                if (me->buttons() != Qt::NoButton) {
                    mLastDragButtons   = static_cast<int>(me->buttons());
                    mLastDragModifiers = static_cast<int>(me->modifiers());
                }
                return false;
            }
            if (type == QEvent::DragEnter || type == QEvent::DragMove) {
                const auto* de = static_cast<QDragMoveEvent*>(event);
                if (de->buttons() != Qt::NoButton)
                    mLastDragButtons = static_cast<int>(de->buttons());
                mLastDragModifiers = static_cast<int>(de->modifiers());
                return false;
            }
            if (type == QEvent::Drop) {
                const auto* de = static_cast<QDropEvent*>(event);
                if (de->buttons() != Qt::NoButton)
                    mLastDragButtons = static_cast<int>(de->buttons());
                mLastDragModifiers = static_cast<int>(de->modifiers());
                return false;
            }

            if (type == QEvent::KeyPress || type == QEvent::KeyRelease) {
                const auto* ke = static_cast<QKeyEvent*>(event);
                if (ke->key() == Qt::Key_Space && !ke->isAutoRepeat()) {
                    const Qt::KeyboardModifiers mods = ke->modifiers() & (Qt::ControlModifier | Qt::AltModifier | Qt::MetaModifier);
                    if (type == QEvent::KeyPress && mods == Qt::NoModifier) {
                        if (!mSpaceDown) {
                            mSpaceDown = true;
                            mSpaceTimer.start();
                            Q_EMIT mBridge->spacePressed();
                        }
                    } else if (type == QEvent::KeyRelease && mSpaceDown) {
                        mSpaceDown = false;
                        Q_EMIT mBridge->spaceReleased(mSpaceTimer.elapsed());
                    }
                }
                return false;
            }

            if (type == QEvent::Wheel) {
                const auto* we = static_cast<QWheelEvent*>(event);
                if (we->modifiers().testFlag(Qt::ControlModifier)) {
                    const int dy = we->angleDelta().y() != 0 ? we->angleDelta().y() : we->pixelDelta().y();
                    if (dy != 0)
                        Q_EMIT mBridge->ctrlScroll(dy > 0 ? 1 : -1);
                    return true;
                }

                // Smooth mouse-wheel scrolling for discrete wheel ticks (leave touchpad pixel scrolling native).
                if (mBridge->animate() && we->phase() == Qt::NoScrollPhase && we->pixelDelta().isNull() && we->angleDelta().y() != 0) {
                    if (auto* win = qobject_cast<QQuickWindow*>(watched)) {
                        if (QQuickItem* flick = findFlickableAt(win, we->position())) {
                            const double currentY = flick->property("contentY").toDouble();
                            const double originY  = flick->property("originY").toDouble();
                            const double maxY     = std::max(originY, originY + flick->property("contentHeight").toDouble() - flick->height());
                            const double step     = (static_cast<double>(we->angleDelta().y()) / 120.0) * 110.0 * std::clamp(mBridge->scrollStrength(), 0.25, 4.0);
                            if (mScrollTarget != flick || !mScrollTimer->isActive()) {
                                mScrollTarget = flick;
                                mTargetY      = currentY;
                            }
                            mTargetY = std::clamp(mTargetY - step, originY, maxY);
                            if (!mScrollTimer->isActive())
                                mScrollTimer->start();
                            return true;
                        }
                    }
                }
            }

            return false;
        }

      private:
        void stepSmoothScroll() {
            if (!mScrollTarget || !mScrollTarget->isVisible()) {
                cancelScrollAnimation();
                return;
            }
            const double currentY = mScrollTarget->property("contentY").toDouble();
            const double originY  = mScrollTarget->property("originY").toDouble();
            const double maxY     = std::max(originY, originY + mScrollTarget->property("contentHeight").toDouble() - mScrollTarget->height());
            mTargetY              = std::clamp(mTargetY, originY, maxY);
            const double diff     = mTargetY - currentY;
            if (std::abs(diff) < 0.75) {
                mScrollTarget->setProperty("contentY", mTargetY);
                cancelScrollAnimation();
                return;
            }
            mScrollTarget->setProperty("contentY", currentY + diff * 0.28);
        }

        CNativeBridge*       mBridge      = nullptr;
        QTimer*              mScrollTimer = nullptr;
        QPointer<QQuickItem> mScrollTarget;
        double               mTargetY   = 0.0;
        bool                 mSpaceDown = false;
        QElapsedTimer        mSpaceTimer;
        int                  mLastDragButtons   = 0;
        int                  mLastDragModifiers = 0;
    };

    CNativeBridge::CNativeBridge(QObject* parent) : QObject(parent), mIsAdmin(::geteuid() == 0), mAlphaBuffer(gAlphaBuffer), mDispatcher(this) {
        if (auto* clipboard = QGuiApplication::clipboard()) {
            connect(clipboard, &QClipboard::dataChanged, this, [this]() {
                mClipboardCached = false;
                emit clipboardChanged();
            });
        }
    }

    CNativeBridge::~CNativeBridge() {
        mDispatcher.invalidate();
    }

    CNativeBridge* CNativeBridge::instance() {
        static QPointer<CNativeBridge> sInstance;
        if (!sInstance) {
            auto* obj = new CNativeBridge(QCoreApplication::instance());
            QQmlEngine::setObjectOwnership(obj, QQmlEngine::CppOwnership);
            sInstance = obj;
        }
        return sInstance.data();
    }

    CNativeBridge* CNativeBridge::create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
        (void)qmlEngine;
        (void)jsEngine;
        return instance();
    }

    bool CNativeBridge::softwareRendering() const {
        if (QQuickWindow::graphicsApi() == QSGRendererInterface::Software)
            return true;
        const QByteArray backend = qgetenv("QT_QUICK_BACKEND");
        return backend == "software" || backend == "softwarecontext";
    }

    QStringList CNativeBridge::decodeOpenPaths(const QStringList& rawPaths) {
        QStringList out;
        out.reserve(rawPaths.size());
        for (const QString& item : rawPaths) {
            if (item.isEmpty() || item.contains(QLatin1Char('\0')))
                continue;
            if (item.startsWith(QLatin1StringView("file://"))) {
                if (const auto decoded = portal::fileUriToPath(item.toStdString()))
                    out.append(QString::fromStdString(decoded->string()));
                continue;
            }
            out.append(item);
        }
        return out;
    }

    void CNativeBridge::configureStartup(const QStringList& initialPaths, const QString& startupMode, bool noDbusService, bool portalOnly, QQmlApplicationEngine* engine) {
        mEngine          = engine;
        mStartupMode     = sanitizeOpenMode(startupMode);
        mPortalOnly      = portalOnly;
        mStartupConsumed = false;
        mPendingQueue.clear();
        const QStringList decoded = decodeOpenPaths(initialPaths);
        if (!decoded.isEmpty())
            mPendingQueue.push_back(SPendingOpen{decoded, mStartupMode});
        mAlphaBuffer = gAlphaBuffer;

        if (mPortalOnly)
            QGuiApplication::setQuitOnLastWindowClosed(false);

        loadTranslatorForLanguage(gPendingLanguage);

        if (mInputFilter == nullptr && QCoreApplication::instance() != nullptr) {
            mInputFilter = new CInputEventFilter(this);
            QCoreApplication::instance()->installEventFilter(mInputFilter);
        }

        QDBusConnection bus = QDBusConnection::sessionBus();
        if (!noDbusService && bus.isConnected()) {
            auto* appHost = new QObject(this);
            new CLoafAppAdaptor(appHost, this);
            bus.registerObject(QString::fromLatin1(kObjectPath), appHost, QDBusConnection::ExportAdaptors);
            bus.registerService(QString::fromLatin1(kServiceName));

            auto* fmHost = new QObject(this);
            new CFileManager1Adaptor(fmHost, this);
            bus.registerObject(QString::fromLatin1(kFileManagerObj), fmHost, QDBusConnection::ExportAdaptors);
            bus.registerService(QString::fromLatin1(kFileManagerSvc));

            if (mPortal == nullptr) {
                mPortal = new CPortalService(this);
                mPortal->setPortalOnly(mPortalOnly);
                QObject::connect(mPortal, &CPortalService::pickerRequested, this, &CNativeBridge::pickerRequested);
                QObject::connect(mPortal, &CPortalService::pickerDismissed, this, &CNativeBridge::pickerDismissed);
                if (!mPortal->registerService() && mPortalOnly)
                    qCWarning(lcNative) << "could not register org.freedesktop.impl.portal.desktop.loaf on session D-Bus";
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
        call << paths << sanitizeOpenMode(mode);
        const QDBusMessage reply = bus.call(call, QDBus::Block, 1500);
        return reply.type() == QDBusMessage::ReplyMessage;
    }

    void CNativeBridge::setApplicationIdentity(const QString& version, const QString& windowClass) {
        const QString cls = windowClass.trimmed();
        QCoreApplication::setApplicationName(cls.isEmpty() || cls == QLatin1StringView("loaf") ? QStringLiteral("Loaf") : cls);
        QCoreApplication::setApplicationVersion(version);
        QGuiApplication::setDesktopFileName(cls.isEmpty() ? QStringLiteral("loaf") : cls);

        const std::string bgOpacityStr = CSettingsStore::getOr("backgroundOpacity", "1.0");
        bool              ok           = false;
        const double      bgOpacity    = QString::fromStdString(bgOpacityStr).toDouble(&ok);
        gAlphaBuffer                   = ok && std::isfinite(bgOpacity) && bgOpacity < 0.999;
        if (gAlphaBuffer)
            QQuickWindow::setDefaultAlphaBuffer(true);
    }

    void CNativeBridge::setApplicationLanguage(const QString& language) {
        gPendingLanguage = language.trimmed();
        if (QCoreApplication::instance() != nullptr)
            (void)applyLanguage(gPendingLanguage, instance()->mEngine);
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
            const QString     code = obj.contains(QStringLiteral("value")) ? obj.value(QStringLiteral("value")).toString() : obj.value(QStringLiteral("code")).toString();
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

    QStringList CNativeBridge::takePendingOpen() {
        mStartupConsumed = true;
        QStringList allPaths;
        while (!mPendingQueue.empty()) {
            allPaths.append(mPendingQueue.front().paths);
            mPendingQueue.pop_front();
        }
        return allPaths;
    }

    void CNativeBridge::queueOpen(const QStringList& paths, const QString& mode) {
        const QStringList decoded  = decodeOpenPaths(paths);
        const QString     safeMode = sanitizeOpenMode(mode);
        if (!mStartupConsumed) {
            if (mPendingQueue.size() < kMaxPendingOpens)
                mPendingQueue.push_back(SPendingOpen{decoded, safeMode});
        }
        emit openRequested(decoded, safeMode);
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
            plainLines.append(p);
            if (!p.startsWith(QLatin1StringView("mtp://"))) {
                const QUrl       u   = QUrl::fromLocalFile(p);
                const QByteArray enc = u.toEncoded();
                urls.append(u);
                gnomePayload.append(enc).append('\n');
                loafPayload.append(enc).append('\n');
            } else {
                loafPayload.append(p.toUtf8()).append('\n');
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
                QStringList paths;
                for (qsizetype i = 1; i < lines.size(); ++i) {
                    const QString& line = lines.at(i);
                    if (line.startsWith(QLatin1StringView("file://"))) {
                        if (const auto decoded = portal::fileUriToPath(line.toStdString()))
                            paths.append(QString::fromStdString(decoded->string()));
                    } else {
                        paths.append(line);
                    }
                }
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

    void CNativeBridge::setApplicationFont(const QString& family, int weight) {
        QFont font = QFontDatabase::systemFont(QFontDatabase::GeneralFont);
        if (!family.isEmpty())
            font.setFamily(family);
        if (weight > 0)
            font.setWeight(static_cast<QFont::Weight>(std::clamp(weight, 100, 900)));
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
        const auto token = mDispatcher.token();
        (void)QtConcurrent::run(bulkThreadPool(), [this, token, path]() {
            const QByteArray rawPath = path.toUtf8();
            CScopedFd        fd(::open(rawPath.constData(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC));
            if (!fd.isValid()) {
                const QString err = QString::fromStdString(std::generic_category().message(errno));
                CGuiDispatcher::post(token, [this, path, err]() { emit checksumsReady(path, QString{}, QString{}, err); });
                return;
            }
            struct stat st{};
            if (::fstat(fd.get(), &st) != 0 || !S_ISREG(st.st_mode)) {
                const QString err = QStringLiteral("Not a regular file");
                CGuiDispatcher::post(token, [this, path, err]() { emit checksumsReady(path, QString{}, QString{}, err); });
                return;
            }
            QCryptographicHash md5(QCryptographicHash::Md5);
            QCryptographicHash sha256(QCryptographicHash::Sha256);
            QByteArray         buf(64 * 1024, Qt::Uninitialized);
            for (;;) {
                const ssize_t n = ::read(fd.get(), buf.data(), static_cast<std::size_t>(buf.size()));
                if (n < 0) {
                    if (errno == EINTR)
                        continue;
                    const QString err = QString::fromStdString(std::generic_category().message(errno));
                    CGuiDispatcher::post(token, [this, path, err]() { emit checksumsReady(path, QString{}, QString{}, err); });
                    return;
                }
                if (n == 0)
                    break;
                const QByteArrayView chunk(buf.constData(), static_cast<qsizetype>(n));
                md5.addData(chunk);
                sha256.addData(chunk);
            }
            const QString md5Hex    = QString::fromLatin1(md5.result().toHex());
            const QString sha256Hex = QString::fromLatin1(sha256.result().toHex());
            CGuiDispatcher::post(token, [this, path, md5Hex, sha256Hex]() { emit checksumsReady(path, md5Hex, sha256Hex, QString{}); });
        });
    }

    void CNativeBridge::cancelScrollAnimation() {
        if (mInputFilter != nullptr)
            mInputFilter->cancelScrollAnimation();
    }

    int CNativeBridge::dropButtons() const {
        if (mInputFilter != nullptr && mInputFilter->dropButtons() != 0)
            return mInputFilter->dropButtons();
        return static_cast<int>(QGuiApplication::mouseButtons());
    }

    int CNativeBridge::dropModifiers() const {
        if (mInputFilter != nullptr && mInputFilter->dropModifiers() != 0)
            return mInputFilter->dropModifiers();
        return static_cast<int>(QGuiApplication::keyboardModifiers());
    }

    void CNativeBridge::setPickerTransient(QObject* window, const QString& parentWindow, bool modal) {
        auto* w = qobject_cast<QWindow*>(window);
        if (w == nullptr)
            return;
        if (parentWindow.startsWith(QLatin1StringView("x11:")) && QGuiApplication::platformName() == QLatin1StringView("xcb")) {
            bool             ok  = false;
            const qulonglong wid = parentWindow.mid(4).toULongLong(&ok, 16);
            if (ok && wid != 0) {
                if (QWindow* foreign = QWindow::fromWinId(static_cast<WId>(wid))) {
                    foreign->setParent(w);
                    w->setTransientParent(foreign);
                }
            }
        }
        if (modal)
            w->setModality(Qt::ApplicationModal);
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
