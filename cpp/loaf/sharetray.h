#pragma once

#include <QDBusAbstractAdaptor>
#include <QDBusArgument>
#include <QDBusObjectPath>
#include <QDBusVariant>
#include <QHash>
#include <QObject>
#include <QStringList>
#include <QTimer>
#include <QVariantMap>

namespace loaf {

// One node of a com.canonical.dbusmenu layout: (ia{sv}av).
struct DBusMenuLayoutItem
{
    int id = 0;
    QVariantMap properties;
    QList<DBusMenuLayoutItem> children;
};

// One entry of GetGroupProperties: (ia{sv}).
struct DBusMenuItemProperties
{
    int id = 0;
    QVariantMap properties;
};

// One entry of EventGroup: (isvu).
struct DBusMenuEvent
{
    int id = 0;
    QString eventId;
    QDBusVariant data;
    uint timestamp = 0;
};

// SNI icon pixmap: (iiay).
struct SniIconPixmap
{
    int width = 0;
    int height = 0;
    QByteArray data;
};

// SNI tooltip: (sa(iiay)ss).
struct SniToolTip
{
    QString iconName;
    QString title;
    QString description;
};

// Keeps Loaf running while a shared link is active, even after its last
// window closes. Shows a tray icon (StatusNotifierItem) listing the links;
// without a tray host it falls back to a notification. Share state lives in
// Rust; this side only reads it and asks Rust to stop links.
class ShareTray : public QObject
{
    Q_OBJECT
public:
    static ShareTray *instance();

    // Re-reads the active links. Safe to call from any thread.
    static void notifyChanged();

    // Builds the menu layout below `parentId`.
    DBusMenuLayoutItem layout(int parentId, int depth) const;
    QVariantMap itemProperties(int id) const;
    void activateItem(int id);
    void refreshLinks();
    // Re-reads the links and rebuilds the tray, menu and process lifetime.
    void update();
    SniToolTip toolTip() const;
    uint revision() const;

Q_SIGNALS:
    // Asks the UI to show a file manager window.
    void openWindowRequested();
    // Asks the UI to show the share dialog on one active share.
    void showShareRequested(const QString &shareId);
    void layoutChanged(uint revision);
    void toolTipChanged();

private Q_SLOTS:
    void onNotificationAction(uint id, const QString &action);
    void onNotificationClosed(uint id, uint reason);

private:
    explicit ShareTray(QObject *parent = nullptr);
    void showTray();
    void hideTray();
    void notifyNoTray();
    void closeNotification();
    void onLastWindowClosed();
    bool anyWindowVisible() const;
    void copyLink(const QString &url);
    void rebuildMenu();

    struct LinkAddress
    {
        QString kind;
        QString label;
        QString url;
    };
    struct Link
    {
        QString id;
        QString name;
        qint64 expiresAt = 0;
        bool starting = false;
        QString internetState = QStringLiteral("loading");
        QList<LinkAddress> links;
    };
    struct Item
    {
        QVariantMap props;
        QList<int> children;
        QString action; // "open", "copy", "qr", "stop", "stop-all"
        QString linkId;
        QString url;
    };

    QList<Link> m_links;
    QHash<int, Item> m_items;
    uint m_revision = 1;
    bool m_trayShown = false;
    bool m_hasHost = false;
    bool m_wasQuitOnLastWindowClosed = true;
    bool m_holding = false;
    QString m_serviceName;
    QObject *m_sniObject = nullptr;
    QObject *m_menuObject = nullptr;
    uint m_notificationId = 0;
    int m_notifiedCount = 0;
    QTimer m_refresh;
};

class StatusNotifierItemAdaptor : public QDBusAbstractAdaptor
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.kde.StatusNotifierItem")
    Q_PROPERTY(QString Category READ category)
    Q_PROPERTY(QString Id READ id)
    Q_PROPERTY(QString Title READ title)
    Q_PROPERTY(QString Status READ status)
    Q_PROPERTY(QString IconName READ iconName)
    Q_PROPERTY(loaf::SniToolTip ToolTip READ toolTip)
    Q_PROPERTY(QDBusObjectPath Menu READ menu)
    Q_PROPERTY(bool ItemIsMenu READ itemIsMenu)
public:
    StatusNotifierItemAdaptor(QObject *host, ShareTray *tray);

    QString category() const { return QStringLiteral("ApplicationStatus"); }
    QString id() const { return QStringLiteral("loaf"); }
    QString title() const { return QStringLiteral("Loaf"); }
    QString status() const { return QStringLiteral("Active"); }
    QString iconName() const { return QStringLiteral("loaf"); }
    SniToolTip toolTip() const { return m_tray->toolTip(); }
    QDBusObjectPath menu() const { return QDBusObjectPath(QStringLiteral("/MenuBar")); }
    bool itemIsMenu() const { return false; }

public Q_SLOTS:
    void Activate(int x, int y);
    void SecondaryActivate(int x, int y);
    void ContextMenu(int x, int y);
    void Scroll(int delta, const QString &orientation);

Q_SIGNALS:
    void NewToolTip();
    void NewStatus(const QString &status);

private:
    ShareTray *m_tray;
};

class DBusMenuAdaptor : public QDBusAbstractAdaptor
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "com.canonical.dbusmenu")
    Q_PROPERTY(uint Version READ version)
    Q_PROPERTY(QString TextDirection READ textDirection)
    Q_PROPERTY(QString Status READ status)
public:
    DBusMenuAdaptor(QObject *host, ShareTray *tray);

    uint version() const { return 3; }
    QString textDirection() const { return QStringLiteral("ltr"); }
    QString status() const { return QStringLiteral("normal"); }

public Q_SLOTS:
    uint GetLayout(int parentId, int recursionDepth, const QStringList &propertyNames,
                   loaf::DBusMenuLayoutItem &layout);
    QList<loaf::DBusMenuItemProperties> GetGroupProperties(const QList<int> &ids,
                                                           const QStringList &propertyNames);
    QDBusVariant GetProperty(int id, const QString &name);
    void Event(int id, const QString &eventId, const QDBusVariant &data, uint timestamp);
    QList<int> EventGroup(const QList<loaf::DBusMenuEvent> &events);
    bool AboutToShow(int id);
    QList<int> AboutToShowGroup(const QList<int> &ids, QList<int> &idErrors);

Q_SIGNALS:
    void LayoutUpdated(uint revision, int parent);

private:
    ShareTray *m_tray;
};

} // namespace loaf

Q_DECLARE_METATYPE(loaf::DBusMenuLayoutItem)
Q_DECLARE_METATYPE(loaf::DBusMenuItemProperties)
Q_DECLARE_METATYPE(loaf::SniToolTip)
Q_DECLARE_METATYPE(loaf::SniIconPixmap)
Q_DECLARE_METATYPE(loaf::DBusMenuEvent)
