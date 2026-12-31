// Native helpers exposed to QML as the `native` context property and to
// Rust through cxx (see src/native.rs).
#pragma once

#include <QDBusAbstractAdaptor>
#include <QFont>
#include <QJsonArray>
#include <QObject>
#include <QColor>
#include <QQuickItem>
#include <QRectF>
#include <QSet>
#include <QStringList>
#include <QVariantMap>
#include <QWindow>

#include "rust/cxx.h"

#include <QMimeDatabase>
#include <QMimeType>

#include <functional>
#include <memory>
class QQmlApplicationEngine;
class QQuickWindow;
class QTimer;

namespace loaf {
class PortalService;
class MimeFilterMatcher
{
public:
    explicit MimeFilterMatcher(const rust::Vec<rust::String> &filterMimes);
    bool matches(rust::Str fileName) const;

private:
    QMimeDatabase database;
    QList<QMimeType> filterTypes;
};

std::unique_ptr<MimeFilterMatcher> new_mime_filter_matcher(const rust::Vec<rust::String> &filterMimes);

class LoafNative : public QObject
{
    Q_OBJECT
    // "tab" (normal) or "mini" (compact window, from --mini).
    Q_PROPERTY(QString startupMode READ startupMode CONSTANT)
    // True when started through D-Bus activation (--portal): only picker
    // windows are shown until a normal open request arrives.
    Q_PROPERTY(bool portalOnly READ portalOnly CONSTANT)
    // True when started as an explicit standalone window (--new-window, admin, or custom --class).
    Q_PROPERTY(bool newWindowOnly READ newWindowOnly CONSTANT)
    // True when started through "Open as Administrator".
    Q_PROPERTY(bool isAdmin READ isAdmin CONSTANT)
    // Whether the window was created with an alpha channel (see native.cpp).
    Q_PROPERTY(bool alphaBuffer READ alphaBuffer CONSTANT)
    // Scroll strength multiplier (1..100, default 33 = 1.0x).
    Q_PROPERTY(int scrollStrength READ scrollStrength WRITE setScrollStrength NOTIFY scrollStrengthChanged)
    // Motion animation flag synced with Theme.animate.
    Q_PROPERTY(bool animate READ animate WRITE setAnimate NOTIFY animateChanged)
    // True while the keyboard is moving focus. Focus rings only show then, so
    // a clicked or hovered button never carries a second outline.
    Q_PROPERTY(bool keyboardNav READ keyboardNav NOTIFY keyboardNavChanged)
    // True while the desktop's power profile is power saver.
    Q_PROPERTY(bool powerSaver READ powerSaver NOTIFY powerSaverChanged)
    // Qt runtime version, e.g. "6.12.0".
    Q_PROPERTY(QString qtVersion READ qtVersion CONSTANT)
    // Scene graph renderer once the first window is up: OpenGL, Vulkan, Software...
    Q_PROPERTY(QString renderer READ renderer NOTIFY rendererChanged)
public:
    explicit LoafNative(QObject *parent = nullptr);

    // Clipboard integration (compatible with standard desktop file managers).
    Q_INVOKABLE void setClipboardFiles(const QStringList &paths, bool cut);
    Q_INVOKABLE QVariantMap clipboardFiles() const;
    Q_INVOKABLE bool clipboardHasFiles() const;
    Q_INVOKABLE void setClipboardText(const QString &text);
    Q_INVOKABLE void clearClipboardIfOurs();

    // MIME type resolution.
    Q_INVOKABLE QString mimeType(const QString &path, bool sniffContents = true) const;
    Q_INVOKABLE QString mimeComment(const QString &path) const;

    // Files passed on the command line or via D-Bus, drained on startup.
    Q_INVOKABLE QStringList takePendingOpen();

    // Portal file chooser backend.
    bool initPortal(bool portalOnly);
    Q_INVOKABLE void respondPicker(const QString &handle, uint code, const QString &resultsJson);
    Q_INVOKABLE void cancelPicker(const QString &handle);
    Q_INVOKABLE bool fileExists(const QString &path) const;
    Q_INVOKABLE QString canonicalPath(const QString &path) const;
    Q_INVOKABLE QString terminalTarget(const QString &path) const;
    // Where the terminal widget's text cursor is, in the widget's coordinates.
    Q_INVOKABLE QRectF cursorRect(QQuickItem *item) const;
    // Writes a colour scheme for the terminal widget and returns its name.
    Q_INVOKABLE QString terminalScheme(const QStringList &palette, const QColor &background,
                                       const QColor &foreground) const;
    Q_INVOKABLE QVariantMap terminalLaunch(const QString &shellPath, const QString &targetFile) const;
    Q_INVOKABLE bool isDirectory(const QString &path) const;
    Q_INVOKABLE bool isWritable(const QString &path) const;
    // Makes a picker window transient for the caller's window on X11
    // ("x11:0x..." handles); Wayland needs xdg-foreign, which Qt Quick does
    // not expose, so there the picker opens unattached.
    Q_INVOKABLE void setPickerTransient(QWindow *window, const QString &parentWindow, bool modal) const;

    void queueOpen(const QStringList &paths, const QString &mode);
    void setPortalMode(bool portal) { m_portalOnly = portal; }
    void setNewWindowMode(bool newWindow) { m_newWindowOnly = newWindow; }
    QString startupMode() const { return m_mode; }
    bool portalOnly() const { return m_portalOnly; }
    bool newWindowOnly() const { return m_newWindowOnly; }
    bool isAdmin() const;
    bool alphaBuffer() const;
    int scrollStrength() const { return m_scrollStrength; }
    void setScrollStrength(int value);
    bool animate() const { return m_animate; }
    void setAnimate(bool value);
    Q_INVOKABLE void cancelScrollAnimation();
    Q_INVOKABLE int systemScrollLines() const;
    bool keyboardNav() const { return m_keyboardNav; }
    bool powerSaver() const { return m_powerSaver; }
    QString qtVersion() const;
    QString renderer() const { return m_renderer; }
    Q_INVOKABLE int dropButtons() const { return m_dropButtons; }
    Q_INVOKABLE int dropModifiers() const { return m_dropModifiers; }
    Q_INVOKABLE QString systemFontFamily() const;
    Q_INVOKABLE void setApplicationFont(const QString &family, int weight = 400);
    Q_INVOKABLE QStringList systemFontFamilies() const;
    Q_INVOKABLE QStringList monospaceFontFamilies() const;
    Q_INVOKABLE QString elideFileName(const QString &name, const QFont &font, qreal maxWidth,
                                      int maxLines = 1, bool isDir = false) const;
    Q_INVOKABLE void computeChecksums(const QString &path);
    // Image tab: applies markup, crop and rotation. Returns an error or "".
    Q_INVOKABLE QString saveImage(const QString &src, const QString &dest, const QString &spec) const;

Q_SIGNALS:
    void scrollStrengthChanged();
    void keyboardNavChanged();
    void powerSaverChanged();
    void rendererChanged();
    void animateChanged();
    void cancelScrollRequested();
    void checksumsReady(const QString &path, const QString &md5, const QString &sha256, const QString &error);
    void ctrlScroll(int delta);
    // Two-finger touchpad scrolling, signed to follow the fingers.
    void touchpadScroll(qreal dx, qreal dy, int phase);
    void spacePressed();
    void spaceReleased(qint64 heldDuration);
    void clipboardChanged();
    void mtpDevicesChanged();
    // mode: "tab" (open folders), "select" (show items), "properties",
    // "window" (raise / new window request).
    void openRequested(const QStringList &paths, const QString &mode);
    // A portal file chooser request arrived; spec is the normalized JSON.
    void pickerRequested(const QString &handle, const QString &spec);
    // The request was closed from the D-Bus side (Request.Close()).
    void pickerDismissed(const QString &handle);
    // The tray asked for the share dialog to show one active share.
    void shareDialogRequested(const QString &shareId);

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private Q_SLOTS:
    void notifyMtpDevicesChanged() { Q_EMIT mtpDevicesChanged(); }
    void onPowerProfilesChanged(const QString &interface, const QVariantMap &changed, const QStringList &invalidated);

private:
    QVariantMap readClipboard() const;
    void watchPowerProfile(int service);
    void watchPlatformProfile();
    void setPowerSaver(bool on);
    void readRenderer(QQuickWindow *window);

    QStringList m_pending;
    QString m_mode = QStringLiteral("tab");
    bool m_portalOnly = false;
    bool m_newWindowOnly = false;
    int m_scrollStrength = 33;
    bool m_animate = true;
    QVariantMap m_clipboard;
    class PortalService *m_portal = nullptr;
    void setKeyboardNav(bool on);
    bool m_keyboardNav = false;
    bool m_powerSaver = false;
    bool m_rendererTracked = false;
    QString m_renderer;
    int m_powerService = 0;
    int m_dropButtons = 0;
    int m_dropModifiers = 0;
};

// org.freedesktop.FileManager1 (used by browsers' "Show in folder").
class FileManager1Adaptor : public QDBusAbstractAdaptor
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.freedesktop.FileManager1")
public:
    FileManager1Adaptor(QObject *host, LoafNative *native);

public Q_SLOTS:
    void ShowFolders(const QStringList &uris, const QString &startupId);
    void ShowItems(const QStringList &uris, const QString &startupId);
    void ShowItemProperties(const QStringList &uris, const QString &startupId);

private:
    LoafNative *m_native;
};

// io.github.m_uvex.Loaf: lets a second `loaf <path>` hand its request to
// the running instance instead of starting another window.
class LoafAppAdaptor : public QDBusAbstractAdaptor
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "io.github.m_uvex.Loaf")
public:
    LoafAppAdaptor(QObject *host, LoafNative *native);

public Q_SLOTS:
    void Open(const QStringList &paths, const QString &mode);

private:
    LoafNative *m_native;
};

// Functions called from Rust.

// Asks an already running Loaf to handle `paths`. Returns true when it did
// (the new process should then exit).
bool forward_to_running_instance(const rust::Vec<rust::String> &paths, rust::Str mode);

// Registers D-Bus services, the `native` context property, the thumbnail
// image provider and translations, and queues `paths` for opening.
void setup_engine(QQmlApplicationEngine &engine, const rust::Vec<rust::String> &paths, rust::Str mode);

// Stores the override locale chosen before the application object exists
// (empty = follow the system locale) and makes it the default locale.
void set_application_language(rust::Str localeName);

// Loads the translator for `localeName` (empty = system locale), installs
// it in place of the previous one, and retranslates the QML engine so the
// whole UI re-renders in the new language. Falls back to English when no
// catalogue matches.
void apply_language(rust::Str localeName);

rust::String languages_json();

// Tells the share tray that the set of active shared links changed. Safe to
// call from any thread.
void share_tray_changed();

// Cancels queued/in-flight thumbnail requests for files directly inside `dir`.
void cancel_thumbnails_for_dir(rust::Str dir);

// Enumerates MTP devices via KDE kiod6 / kmtpd over D-Bus without blocking the UI thread.
// Returns a JSON-encoded array of MTP device objects:
// [{"name": "...", "udi": "...", "url": "...", "model": "...", "icon": "device-mobile",
//   "total_bytes": N, "free_bytes": N}, ...]
rust::String list_kmtp_devices_json();

// Lists directory contents of an MTP URL via KDE kiod6 / kmtpd D-Bus directly.
// Returns JSON object: { "entries": [...], "error": "..." }
rust::String list_mtp_directory(rust::Str url);

// Performs an MTP operation (stat, mkdir, rename, delete, download, upload).
// Returns JSON object: { "ok": true, ... } or { "error": "..." }
rust::String mtp_operation_json(rust::Str action, rust::Str url, rust::Str argument);

// Browses and resolves mDNS services via org.freedesktop.Avahi on the system bus.
// Returns JSON array: [{"name": "...", "service": "...", "host": "...", "address": "..."}, ...]
rust::String avahi_browse_service_json(rust::Str service_type, int32_t timeout_ms);

class AvahiServiceBrowser : public QObject
{
    Q_OBJECT
public:
    using Callback = std::function<void(QJsonArray)>;

    static void start(const QString &serviceType, int timeoutMs, Callback onFinished);
    static QJsonArray discoverSync(const QString &serviceType, int timeoutMs);

private Q_SLOTS:
    void onItemNew(int iface, int proto, const QString &name, const QString &type,
                   const QString &domain, uint flags);
    void onAllForNow();
    void onFailure(const QString &error);

private:
    AvahiServiceBrowser(QString serviceType, int timeoutMs, Callback onFinished, QObject *parent);
    ~AvahiServiceBrowser() override;

    void launch();
    void launchLegacyBrowser();
    void attachBrowser(const QString &browserPath, bool needsStart);
    void finish();

    QString m_serviceType;
    int m_timeoutMs = 3500;
    Callback m_onFinished;
    QTimer *m_timer = nullptr;
    QString m_browserPath;
    QSet<QString> m_seenItems;
    QJsonArray m_records;
    int m_pendingResolves = 0;
    bool m_allForNow = false;
    bool m_finished = false;
};

class MtpTransferReceiver : public QObject
{
    Q_OBJECT
public:
    explicit MtpTransferReceiver(QObject *parent = nullptr) : QObject(parent) {}

public Q_SLOTS:
    void onCopyFinished(int result) {
        m_finished = true;
        m_result = result;
        Q_EMIT finished();
    }
    void onCopyProgress(quint64 sent, quint64 total) {
        m_progressSent = sent;
        m_progressTotal = total;
        Q_EMIT progressReceived();
    }

Q_SIGNALS:
    void finished();
    void progressReceived();

public:
    bool m_finished = false;
    int m_result = -1;
    quint64 m_progressSent = 0;
    quint64 m_progressTotal = 0;
};

// MIME helpers for Rust.
rust::String mime_type_for(rust::Str path, bool sniff);
rust::String mime_comment_for(rust::Str mime);

// Dominant vivid colour of an image as "#rrggbb" (empty on failure). Used to
// seed the wallpaper palette when only the wallpaper image is known.
rust::String image_seed_color(rust::Str path);

// "W × H" from the image header, without decoding it (empty on failure).
rust::String image_dimensions(rust::Str path);

// Sets the application name / desktop file id (Wayland app id, X11 window
// class) from `window_class`.
void set_application_identity(rust::Str version, rust::Str window_class);

bool verify_m3shapes();

} // namespace loaf
