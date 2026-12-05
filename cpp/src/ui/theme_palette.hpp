#pragma once

#include "qcolor.h"
#include "qobject.h"
#include "qstring.h"
#include "qvariant.h"

class QJSEngine;
class QQmlEngine;

namespace loaf {

    // Ownership: C++-owned singleton exposed to QML as ThemePalette.
    class CThemePalette : public QObject {
        Q_OBJECT

      public:
        static CThemePalette*   instance();
        static CThemePalette*   create(QQmlEngine* qmlEngine, QJSEngine* jsEngine);

        Q_INVOKABLE QVariantMap paletteFor(const QString& accentName, const QString& wallpaperColorsJson) const;
        Q_INVOKABLE QColor      onColor(const QColor& c) const;
        Q_INVOKABLE QString     systemIcon(const QString& iconSource, const QString& customTheme, const QString& name) const;

      private:
        explicit CThemePalette(QObject* parent = nullptr);
    };

} // namespace loaf
