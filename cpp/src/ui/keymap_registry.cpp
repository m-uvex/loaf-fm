#include "keymap_registry.hpp"

#include "../core/settings_store.hpp"

#include "qcoreapplication.h"
#include "qjsengine.h"
#include "qjsondocument.h"
#include "qjsonobject.h"
#include "qnamespace.h"
#include "qpointer.h"
#include "qqmlengine.h"
#include "qstringlist.h"

#include <array>
#include <string_view>

namespace loaf {

    namespace {

        struct SDefaultKeybind {
            std::string_view id;
            std::string_view seq;
        };

        constexpr std::array<SDefaultKeybind, 41> kDefaultKeybindings = {{
            {"undo", "Ctrl+Z"},
            {"redo", "Ctrl+Shift+Z"},
            {"copy", "Ctrl+C"},
            {"cut", "Ctrl+X"},
            {"paste", "Ctrl+V"},
            {"selectAll", "Ctrl+A"},
            {"invertSelection", "Ctrl+Shift+I"},
            {"selectPattern", "Ctrl+S"},
            {"toggleHidden", "Ctrl+H"},
            {"editPath", "Ctrl+L"},
            {"search", "Ctrl+F"},
            {"rename", "F2"},
            {"quickLook", "Space"},
            {"cloneQuickLook", "Ctrl+Shift+Space"},
            {"closeQuickLook", "Escape"},
            {"trash", "Delete"},
            {"deletePermanent", "Shift+Delete"},
            {"back", "Alt+Left"},
            {"forward", "Alt+Right"},
            {"up", "Alt+Up"},
            {"home", "Alt+Home"},
            {"backAlt", "Backspace"},
            {"refresh", "F5"},
            {"newTab", "Ctrl+T"},
            {"closeTab", "Ctrl+W"},
            {"nextTab", "Ctrl+Tab"},
            {"prevTab", "Ctrl+Shift+Tab"},
            {"newWindow", "Ctrl+N"},
            {"newFolder", "Ctrl+Shift+N"},
            {"toggleSplit", "F3"},
            {"toggleSidebar", "F9"},
            {"zoomIn", "Ctrl+="},
            {"zoomOut", "Ctrl+-"},
            {"zoomReset", "Ctrl+0"},
            {"viewGrid", "Ctrl+1"},
            {"viewList", "Ctrl+2"},
            {"viewBookshelf", "Ctrl+3"},
            {"bookmark", "Ctrl+D"},
            {"copyPath", "Ctrl+Shift+C"},
            {"properties", "Alt+Return"},
            {"quit", "Ctrl+Q"},
        }};

        std::string_view                          lookupDefault(std::string_view id) {
            for (const auto& kb : kDefaultKeybindings) {
                if (kb.id == id)
                    return kb.seq;
            }
            return {};
        }

    } // namespace

    CKeymapRegistry::CKeymapRegistry(QObject* parent) : QObject(parent) {
        loadFromStore();
    }

    CKeymapRegistry* CKeymapRegistry::instance() {
        static QPointer<CKeymapRegistry> inst;
        if (!inst)
            inst = new CKeymapRegistry(QCoreApplication::instance());
        return inst;
    }

    CKeymapRegistry* CKeymapRegistry::create(QQmlEngine* qmlEngine, QJSEngine* jsEngine) {
        Q_UNUSED(qmlEngine);
        Q_UNUSED(jsEngine);
        CKeymapRegistry* inst = instance();
        QQmlEngine::setObjectOwnership(inst, QQmlEngine::CppOwnership);
        return inst;
    }

    void CKeymapRegistry::loadFromStore() {
        mOverrides.clear();
        const auto raw = CSettingsStore::get("keybindings");
        if (!raw || raw->empty())
            return;
        const QJsonDocument doc = QJsonDocument::fromJson(QByteArray::fromStdString(*raw));
        if (!doc.isObject())
            return;
        const QJsonObject obj = doc.object();
        for (auto it = obj.constBegin(); it != obj.constEnd(); ++it) {
            if (it.value().isString()) {
                const std::string val = it.value().toString().toStdString();
                if (!val.empty())
                    mOverrides[it.key().toStdString()] = val;
            }
        }
    }

    void CKeymapRegistry::saveToStore() const {
        QJsonObject obj;
        for (const auto& [k, v] : mOverrides)
            obj.insert(QString::fromStdString(k), QString::fromStdString(v));
        CSettingsStore::set("keybindings", QJsonDocument(obj).toJson(QJsonDocument::Compact).toStdString());
    }

    void CKeymapRegistry::reload() {
        loadFromStore();
        ++mRevision;
        Q_EMIT changed();
    }

    QString CKeymapRegistry::defaultShortcut(const QString& action) const {
        const auto seq = lookupDefault(action.toStdString());
        return QString::fromUtf8(seq.data(), static_cast<qsizetype>(seq.size()));
    }

    QString CKeymapRegistry::shortcutFor(const QString& action) const {
        const std::string key = action.toStdString();
        if (const auto it = mOverrides.find(key); it != mOverrides.end() && !it->second.empty())
            return QString::fromStdString(it->second);
        const auto def = lookupDefault(key);
        return QString::fromUtf8(def.data(), static_cast<qsizetype>(def.size()));
    }

    void CKeymapRegistry::setShortcut(const QString& action, const QString& seq) {
        const std::string key = action.toStdString();
        const std::string val = seq.toStdString();
        if (val.empty() || val == lookupDefault(key))
            mOverrides.erase(key);
        else
            mOverrides[key] = val;
        saveToStore();
        ++mRevision;
        Q_EMIT changed();
    }

    void CKeymapRegistry::resetShortcut(const QString& action) {
        setShortcut(action, {});
    }

    void CKeymapRegistry::resetAll() {
        if (mOverrides.empty())
            return;
        mOverrides.clear();
        saveToStore();
        ++mRevision;
        Q_EMIT changed();
    }

    QString CKeymapRegistry::findConflict(const QString& action, const QString& seq) const {
        if (seq.isEmpty())
            return {};
        for (const auto& kb : kDefaultKeybindings) {
            const QString id = QString::fromUtf8(kb.id.data(), static_cast<qsizetype>(kb.id.size()));
            if (id != action && shortcutFor(id).compare(seq, Qt::CaseInsensitive) == 0)
                return id;
        }
        return {};
    }

    QString CKeymapRegistry::keyEventToSequence(int key, int modifiers, const QString& text) const {
        if (key == Qt::Key_Control || key == Qt::Key_Shift || key == Qt::Key_Alt || key == Qt::Key_Meta || key == Qt::Key_AltGr)
            return {};
        QStringList parts;
        if ((modifiers & Qt::ControlModifier) != 0)
            parts << QStringLiteral("Ctrl");
        if ((modifiers & Qt::AltModifier) != 0)
            parts << QStringLiteral("Alt");
        if ((modifiers & Qt::ShiftModifier) != 0)
            parts << QStringLiteral("Shift");
        if ((modifiers & Qt::MetaModifier) != 0)
            parts << QStringLiteral("Meta");

        QString keyName;
        switch (key) {
            case Qt::Key_Space: keyName = QStringLiteral("Space"); break;
            case Qt::Key_Return: keyName = QStringLiteral("Return"); break;
            case Qt::Key_Enter: keyName = QStringLiteral("Enter"); break;
            case Qt::Key_Delete: keyName = QStringLiteral("Delete"); break;
            case Qt::Key_Backspace: keyName = QStringLiteral("Backspace"); break;
            case Qt::Key_Tab:
            case Qt::Key_Backtab: keyName = QStringLiteral("Tab"); break;
            case Qt::Key_Left: keyName = QStringLiteral("Left"); break;
            case Qt::Key_Right: keyName = QStringLiteral("Right"); break;
            case Qt::Key_Up: keyName = QStringLiteral("Up"); break;
            case Qt::Key_Down: keyName = QStringLiteral("Down"); break;
            case Qt::Key_Home: keyName = QStringLiteral("Home"); break;
            case Qt::Key_End: keyName = QStringLiteral("End"); break;
            case Qt::Key_PageUp: keyName = QStringLiteral("PgUp"); break;
            case Qt::Key_PageDown: keyName = QStringLiteral("PgDown"); break;
            case Qt::Key_Plus: keyName = QStringLiteral("+"); break;
            case Qt::Key_Equal: keyName = QStringLiteral("="); break;
            case Qt::Key_Minus: keyName = QStringLiteral("-"); break;
            default:
                if (key >= Qt::Key_F1 && key <= Qt::Key_F12)
                    keyName = QStringLiteral("F%1").arg(key - Qt::Key_F1 + 1);
                else if (key >= Qt::Key_A && key <= Qt::Key_Z)
                    keyName = QString(QChar(key));
                else if (key >= Qt::Key_0 && key <= Qt::Key_9)
                    keyName = QString(QChar(key));
                else if (text.size() == 1 && text.at(0).unicode() > 32)
                    keyName = text.toUpper();
                break;
        }
        if (keyName.isEmpty())
            return {};
        parts << keyName;
        return parts.join(QLatin1Char('+'));
    }

    QVariantMap CKeymapRegistry::bindingsMap() const {
        QVariantMap map;
        for (const auto& [k, v] : mOverrides)
            map.insert(QString::fromStdString(k), QString::fromStdString(v));
        return map;
    }

    QVariantMap CKeymapRegistry::defaultsMap() const {
        QVariantMap map;
        for (const auto& kb : kDefaultKeybindings)
            map.insert(QString::fromUtf8(kb.id.data(), static_cast<qsizetype>(kb.id.size())), QString::fromUtf8(kb.seq.data(), static_cast<qsizetype>(kb.seq.size())));
        return map;
    }

} // namespace loaf
