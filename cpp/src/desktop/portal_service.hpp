#pragma once

#include "../core/error.hpp"

#include "qdbusabstractadaptor.h"
#include "qdbusargument.h"
#include "qdbusextratypes.h"
#include "qdbusmessage.h"
#include "qjsonobject.h"
#include "qlist.h"
#include "qmap.h"
#include "qobject.h"
#include "qstring.h"
#include "qvariant.h"

#include <filesystem>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace loaf {

    class CNativeBridge;

    namespace portal {

        enum class EFilterKind {
            Glob,
            MimeType,
        };

        struct SFilterPattern {
            EFilterKind                         kind = EFilterKind::Glob;
            std::string                         pattern;

            [[nodiscard]] static SFilterPattern create(EFilterKind kind, std::string_view pattern);
            bool                                operator==(const SFilterPattern&) const = default;
        };

        struct SFilter {
            std::string                                 name;
            std::vector<SFilterPattern>                 patterns;

            [[nodiscard]] static std::optional<SFilter> fromJson(const QJsonValue& value);
            [[nodiscard]] static std::optional<SFilter> parse(std::string_view json);
            [[nodiscard]] bool                          matches(std::string_view fileName, const std::function<bool(std::string_view, const SFilter&)>& mimeMatches) const;
            [[nodiscard]] bool                          isCatchAll() const;
            [[nodiscard]] std::vector<std::string>      extensions() const;
            bool                                        operator==(const SFilter&) const = default;
        };

        [[nodiscard]] std::string                          pathToFileUri(const std::filesystem::path& path);
        [[nodiscard]] std::optional<std::filesystem::path> fileUriToPath(std::string_view uri);
        [[nodiscard]] bool                                 isValidDbusRequestHandle(std::string_view handle);

        [[nodiscard]] TResult<QJsonObject>                 normalizeRequest(std::string_view rawJson);
        [[nodiscard]] std::string                          normalizeRequestJson(std::string_view rawJson);

    } // namespace portal

    // D-Bus wire types for org.freedesktop.impl.portal.FileChooser.
    struct SPortalPattern {
        uint    kind = 0;
        QString pattern;
    };

    struct SPortalFilter {
        QString               name;
        QList<SPortalPattern> patterns;
    };

    struct SPortalChoicePair {
        QString id;
        QString label;
    };

    struct SPortalChoice {
        QString                  label;
        QString                  id;
        QList<SPortalChoicePair> values;
        QString                  selected;
    };

    QDBusArgument&       operator<<(QDBusArgument& argument, const SPortalPattern& pattern);
    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalPattern& pattern);
    QDBusArgument&       operator<<(QDBusArgument& argument, const SPortalFilter& filter);
    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalFilter& filter);
    QDBusArgument&       operator<<(QDBusArgument& argument, const SPortalChoicePair& pair);
    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalChoicePair& pair);
    QDBusArgument&       operator<<(QDBusArgument& argument, const SPortalChoice& choice);
    const QDBusArgument& operator>>(const QDBusArgument& argument, SPortalChoice& choice);

    // Parented to CNativeBridge (Qt parent-child ownership).
    class CPortalService : public QObject {
        Q_OBJECT
      public:
        explicit CPortalService(CNativeBridge* nativeBridge);

        void               setPortalOnly(bool portalOnly);
        [[nodiscard]] bool registerService();

        void start(const QString& kind, const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options,
                   const QDBusMessage& message);
        void closeRequest(const QString& handle);
        void respond(const QString& handle, uint code, const QString& resultsJson);

      Q_SIGNALS:
        void pickerRequested(const QString& handle, const QString& specJson);
        void pickerDismissed(const QString& handle);

      private:
        struct SPendingRequest {
            QDBusMessage reply;
            QObject*     requestObject = nullptr;
        };

        void                                         beginRequest(const QString& handle, const QString& spec);
        void                                         finishRequest(const QString& handle, QObject* requestObject, bool dismissed);
        void                                         quitIfIdle();
        [[nodiscard]] std::optional<SPendingRequest> takePending(const QString& handle);

        CNativeBridge*                               mNativeBridge = nullptr;
        bool                                         mPortalOnly   = false;
        QMap<QString, SPendingRequest>               mPending;
    };

    class CPortalFileChooserAdaptor : public QDBusAbstractAdaptor {
        Q_OBJECT
        Q_CLASSINFO("D-Bus Interface", "org.freedesktop.impl.portal.FileChooser")
        Q_PROPERTY(uint version READ version CONSTANT)
      public:
        CPortalFileChooserAdaptor(QObject* host, CPortalService* service);
        [[nodiscard]] uint version() const;

      public Q_SLOTS:
        void OpenFile(const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options,
                      const QDBusMessage& message);
        void SaveFile(const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options,
                      const QDBusMessage& message);
        void SaveFiles(const QDBusObjectPath& handle, const QString& appId, const QString& parentWindow, const QString& title, const QVariantMap& options,
                       const QDBusMessage& message);

      private:
        CPortalService* mService = nullptr;
    };

    class CPortalRequestAdaptor : public QDBusAbstractAdaptor {
        Q_OBJECT
        Q_CLASSINFO("D-Bus Interface", "org.freedesktop.impl.portal.Request")
      public:
        CPortalRequestAdaptor(QObject* host, CPortalService* service, const QString& handle);

      public Q_SLOTS:
        void Close(const QDBusMessage& message);

      private:
        CPortalService* mService = nullptr;
        QString         mHandle;
    };

} // namespace loaf

Q_DECLARE_METATYPE(loaf::SPortalPattern)
Q_DECLARE_METATYPE(QList<loaf::SPortalPattern>)
Q_DECLARE_METATYPE(loaf::SPortalFilter)
Q_DECLARE_METATYPE(QList<loaf::SPortalFilter>)
Q_DECLARE_METATYPE(loaf::SPortalChoicePair)
Q_DECLARE_METATYPE(QList<loaf::SPortalChoicePair>)
Q_DECLARE_METATYPE(loaf::SPortalChoice)
Q_DECLARE_METATYPE(QList<loaf::SPortalChoice>)
