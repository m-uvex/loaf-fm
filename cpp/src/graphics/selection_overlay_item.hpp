#pragma once

#include "qcolor.h"
#include "qqmlintegration.h"
#include "qquickitem.h"
#include "qvariant.h"

namespace loaf {

    // Scene-graph selection highlight overlay (replaces Canvas in FilePane.qml).
    // Ownership: QML-parented QQuickItem; scene-graph node owned by Qt Quick render thread.
    class CSelectionOverlayItem : public QQuickItem {
        Q_OBJECT

        Q_PROPERTY(QVariantList rectangles READ rectangles WRITE setRectangles NOTIFY rectanglesChanged)
        Q_PROPERTY(QColor fillColor READ fillColor WRITE setFillColor NOTIFY fillColorChanged)
        Q_PROPERTY(double cornerRadius READ cornerRadius WRITE setCornerRadius NOTIFY cornerRadiusChanged)

      public:
        explicit CSelectionOverlayItem(QQuickItem* parent = nullptr);

        [[nodiscard]] QVariantList rectangles() const {
            return mRectangles;
        }
        void                 setRectangles(const QVariantList& value);

        [[nodiscard]] QColor fillColor() const {
            return mFillColor;
        }
        void                 setFillColor(const QColor& value);

        [[nodiscard]] double cornerRadius() const {
            return mCornerRadius;
        }
        void setCornerRadius(double value);

      Q_SIGNALS:
        void rectanglesChanged();
        void fillColorChanged();
        void cornerRadiusChanged();

      protected:
        void     geometryChange(const QRectF& newGeometry, const QRectF& oldGeometry) override;
        QSGNode* updatePaintNode(QSGNode* oldNode, UpdatePaintNodeData* data) override;

      private:
        QVariantList mRectangles;
        QColor       mFillColor    = QColor(100, 150, 255, 64);
        double       mCornerRadius = 10.0;
    };

} // namespace loaf
