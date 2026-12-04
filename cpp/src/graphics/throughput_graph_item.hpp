#pragma once

#include "qcolor.h"
#include "qqmlintegration.h"
#include "qquickitem.h"
#include "qvariant.h"

namespace loaf {

    // Scene-graph throughput sparkline/area graph (no Canvas).
    // Ownership: QML-parented QQuickItem; scene-graph node owned by Qt Quick render thread.
    class CThroughputGraphItem : public QQuickItem {
        Q_OBJECT
        QML_NAMED_ELEMENT(ThroughputGraph)

        Q_PROPERTY(QVariantList samples READ samples WRITE setSamples NOTIFY samplesChanged)
        Q_PROPERTY(QColor lineColor READ lineColor WRITE setLineColor NOTIFY lineColorChanged)
        Q_PROPERTY(QColor fillColor READ fillColor WRITE setFillColor NOTIFY fillColorChanged)

      public:
        explicit CThroughputGraphItem(QQuickItem* parent = nullptr);

        [[nodiscard]] QVariantList samples() const {
            return mSamples;
        }
        void                 setSamples(const QVariantList& value);

        [[nodiscard]] QColor lineColor() const {
            return mLineColor;
        }
        void                 setLineColor(const QColor& value);

        [[nodiscard]] QColor fillColor() const {
            return mFillColor;
        }
        void setFillColor(const QColor& value);

      Q_SIGNALS:
        void samplesChanged();
        void lineColorChanged();
        void fillColorChanged();

      protected:
        QSGNode* updatePaintNode(QSGNode* oldNode, UpdatePaintNodeData* data) override;

      private:
        QVariantList mSamples;
        QColor       mLineColor = QColor(64, 156, 255);
        QColor       mFillColor = QColor(64, 156, 255, 48);
    };

} // namespace loaf
