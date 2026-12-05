#pragma once

#include "qcolor.h"
#include "qqmlintegration.h"
#include "qquickitem.h"
#include "qstring.h"
#include "qvariant.h"

namespace loaf {

    // Scene-graph QR code renderer (replaces Canvas in LoafQrCode.qml).
    // Ownership: QML-parented QQuickItem; scene-graph node owned by Qt Quick render thread.
    class CQrCodeItem : public QQuickItem {
        Q_OBJECT

        Q_PROPERTY(QString text READ text WRITE setText NOTIFY textChanged)
        Q_PROPERTY(QVariantMap matrix READ matrix WRITE setMatrix NOTIFY matrixChanged)
        Q_PROPERTY(int quietModules READ quietModules WRITE setQuietModules NOTIFY quietModulesChanged)
        Q_PROPERTY(QColor moduleColor READ moduleColor WRITE setModuleColor NOTIFY moduleColorChanged)
        Q_PROPERTY(QColor cardColor READ cardColor WRITE setCardColor NOTIFY cardColorChanged)

      public:
        explicit CQrCodeItem(QQuickItem* parent = nullptr);

        [[nodiscard]] QString text() const {
            return mText;
        }
        void                      setText(const QString& value);

        [[nodiscard]] QVariantMap matrix() const {
            return mMatrix;
        }
        void              setMatrix(const QVariantMap& value);

        [[nodiscard]] int quietModules() const {
            return mQuietModules;
        }
        void                 setQuietModules(int value);

        [[nodiscard]] QColor moduleColor() const {
            return mModuleColor;
        }
        void                 setModuleColor(const QColor& value);

        [[nodiscard]] QColor cardColor() const {
            return mCardColor;
        }
        void setCardColor(const QColor& value);

      Q_SIGNALS:
        void textChanged();
        void matrixChanged();
        void quietModulesChanged();
        void moduleColorChanged();
        void cardColorChanged();

      protected:
        void     geometryChange(const QRectF& newGeometry, const QRectF& oldGeometry) override;
        QSGNode* updatePaintNode(QSGNode* oldNode, UpdatePaintNodeData* data) override;

      private:
        void        encodeFromText();

        QString     mText;
        QVariantMap mMatrix;
        int         mMatrixSize = 0;
        QString     mMatrixBits;
        int         mQuietModules = 2;
        QColor      mModuleColor  = Qt::black;
        QColor      mCardColor    = Qt::white;
    };

} // namespace loaf
