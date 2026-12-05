#pragma once

#include "qobject.h"
#include "qstring.h"
#include "qvariant.h"

class QJSEngine;
class QQmlEngine;

namespace loaf {

    // Ownership: C++-owned singleton exposed to QML as LoafFormat.
    class CLoafFormat : public QObject {
        Q_OBJECT

      public:
        static CLoafFormat* instance();
        static CLoafFormat* create(QQmlEngine* qmlEngine, QJSEngine* jsEngine);

        Q_INVOKABLE QString formatBytes(double bytes) const;
        Q_INVOKABLE QString number(double value) const;
        Q_INVOKABLE QString plural(int count, const QString& one, const QString& many) const;
        Q_INVOKABLE QString relativeTime(qint64 timestampSeconds) const;
        Q_INVOKABLE QString categoryName(const QString& key) const;
        Q_INVOKABLE QString substitute(const QString& tmpl, const QVariantList& values) const;
        Q_INVOKABLE QString gameEmblemIcon(const QString& title) const;
        Q_INVOKABLE QString formatQuickLookHtml(const QString& text, const QString& kind, const QString& language, bool lowPower, const QVariantMap& colors) const;

      private:
        explicit CLoafFormat(QObject* parent = nullptr);
    };

} // namespace loaf
