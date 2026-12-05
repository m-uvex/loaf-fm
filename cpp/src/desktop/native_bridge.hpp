#pragma once

#include "../core/gui_dispatcher.hpp"

#include "qjsonarray.h"
#include "qjsonobject.h"
#include "qmimedatabase.h"
#include "qobject.h"
#include "qpointer.h"
#include "qqmlintegration.h"
#include "qstring.h"
#include "qstringlist.h"
#include "qvariant.h"

#include <deque>
#include <memory>

class QJSEngine;
class QQmlApplicationEngine;
class QQmlEngine;
class QTranslator;

namespace loaf {

    class CInputEventFilter;
    class CPortalService;

    // Ownership: C++-owned singleton (QQmlEngine::CppOwnership) exposed to QML as NativeBridge.
    class CNativeBridge : public QObject {
        Q_OBJECT

        Q_PROPERTY(QString startupMode READ startupMode CONSTANT)
        Q_PROPERTY(bool portalOnly READ portalOnly CONSTANT)
        Q_PROPERTY(bool isAdmin READ isAdmin CONSTANT)
        Q_PROPERTY(bool alphaBuffer READ alphaBuffer CONSTANT)
        Q_PROPERTY(bool softwareRendering READ softwareRendering CONSTANT)
        Q_PROPERTY(double scrollStrength READ scrollStrength WRITE setScrollStrength NOTIFY scrollStrengthChanged)
        Q_PROPERTY(bool animate READ animate WRITE setAnimate NOTIFY animateChanged)

      public:
        static CNativeBridge*     instance();
        static CNativeBridge*     create(QQmlEngine* qmlEngine, QJSEngine* jsEngine);

        void                      configureStartup(const QStringList& initialPaths, const QString& startupMode, bool noDbusService, bool portalOnly, QQmlApplicationEngine* engine);

        [[nodiscard]] static bool forwardToRunningInstance(const QStringList& paths, const QString& mode);
        static void               setApplicationIdentity(const QString& version, const QString& windowClass);
        static void               setApplicationLanguage(const QString& language);
        static bool               applyLanguage(const QString& language, QQmlApplicationEngine* engine);
        [[nodiscard]] static QString     languagesJson();
        [[nodiscard]] static QStringList decodeOpenPaths(const QStringList& rawPaths);

        [[nodiscard]] QString            startupMode() const {
            return mStartupMode;
        }
        [[nodiscard]] bool portalOnly() const {
            return mPortalOnly;
        }
        [[nodiscard]] bool isAdmin() const {
            return mIsAdmin;
        }
        [[nodiscard]] bool alphaBuffer() const {
            return mAlphaBuffer;
        }
        [[nodiscard]] bool   softwareRendering() const;
        [[nodiscard]] double scrollStrength() const {
            return mScrollStrength;
        }
        void               setScrollStrength(double value);
        [[nodiscard]] bool animate() const {
            return mAnimate;
        }
        void                    setAnimate(bool value);

        Q_INVOKABLE QStringList takePendingOpen();
        Q_INVOKABLE void        queueOpen(const QStringList& paths, const QString& mode);

        Q_INVOKABLE void        setClipboardFiles(const QStringList& paths, bool cut);
        Q_INVOKABLE QVariantMap clipboardFiles();
        Q_INVOKABLE bool        clipboardHasFiles();
        Q_INVOKABLE void        setClipboardText(const QString& text);
        Q_INVOKABLE void        clearClipboardIfOurs();

        Q_INVOKABLE QString     mimeType(const QString& path) const;
        Q_INVOKABLE QString     mimeComment(const QString& path) const;
        Q_INVOKABLE bool        fileExists(const QString& path) const;
        Q_INVOKABLE bool        isDirectory(const QString& path) const;
        Q_INVOKABLE bool        isWritable(const QString& path) const;

        Q_INVOKABLE QString     systemFontFamily() const;
        Q_INVOKABLE void        setApplicationFont(const QString& family, int weight = 400);
        Q_INVOKABLE QStringList systemFontFamilies() const;
        Q_INVOKABLE QStringList monospaceFontFamilies() const;

        Q_INVOKABLE void        computeChecksums(const QString& path);
        Q_INVOKABLE void        cancelScrollAnimation();
        Q_INVOKABLE int         dropButtons() const;
        Q_INVOKABLE int         dropModifiers() const;
        Q_INVOKABLE void        setPickerTransient(QObject* window, const QString& parentWindow, bool modal);
        Q_INVOKABLE void        respondPicker(const QString& handle, uint code, const QString& resultsJson);
        Q_INVOKABLE QString     phosphorGlyph(const QString& name) const;
        Q_INVOKABLE QStringList phosphorGlyphNames() const;

      signals:
        void scrollStrengthChanged();
        void animateChanged();
        void openRequested(const QStringList& paths, const QString& mode);
        void pickerRequested(const QString& handle, const QString& spec);
        void pickerDismissed(const QString& handle);
        void clipboardChanged();
        void checksumsReady(const QString& path, const QString& md5, const QString& sha256, const QString& error);
        void ctrlScroll(int delta);
        void spacePressed();
        void spaceReleased(qint64 durationMs);
        void mtpDevicesChanged();

      private:
        struct SPendingOpen {
            QStringList paths;
            QString     mode;
        };

        explicit CNativeBridge(QObject* parent = nullptr);
        ~CNativeBridge() override;

        void                            refreshClipboardCache();

        QString                         mStartupMode;
        bool                            mPortalOnly      = false;
        bool                            mIsAdmin         = false;
        bool                            mAlphaBuffer     = false;
        double                          mScrollStrength  = 1.0;
        bool                            mAnimate         = true;
        bool                            mStartupConsumed = false;
        std::deque<SPendingOpen>        mPendingQueue;
        QVariantMap                     mClipboardCache;
        bool                            mClipboardCached = false;
        QMimeDatabase                   mMimeDb;
        QPointer<QQmlApplicationEngine> mEngine;
        CPortalService*                 mPortal      = nullptr;
        CInputEventFilter*              mInputFilter = nullptr;
        CGuiDispatcher                  mDispatcher;
    };

} // namespace loaf
