#include "selection_overlay_item.hpp"

#include "qrect.h"
#include "qsgflatcolormaterial.h"
#include "qsggeometry.h"
#include "qsgnode.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace loaf {
    namespace {

        constexpr float kPi = 3.14159265358979323846F;

        void            appendRoundedRect(std::vector<QSGGeometry::Point2D>& verts, float x, float y, float w, float h, float r) {
            if (w <= 0.0F || h <= 0.0F)
                return;
            const float                       radius = std::min(r, std::min(w, h) * 0.5F);
            const float                       cx     = x + w * 0.5F;
            const float                       cy     = y + h * 0.5F;

            constexpr int                     kSteps = 5;
            std::vector<QSGGeometry::Point2D> ring;
            ring.reserve(static_cast<std::size_t>(kSteps + 1) * 4U);

            const auto addArc = [&](float acx, float acy, float startAngle, float endAngle) {
                for (int i = 0; i <= kSteps; ++i) {
                    const float          t   = static_cast<float>(i) / static_cast<float>(kSteps);
                    const float          ang = startAngle + (endAngle - startAngle) * t;
                    QSGGeometry::Point2D pt{};
                    pt.set(acx + std::cos(ang) * radius, acy + std::sin(ang) * radius);
                    ring.push_back(pt);
                }
            };

            addArc(x + w - radius, y + radius, -kPi * 0.5F, 0.0F);
            addArc(x + w - radius, y + h - radius, 0.0F, kPi * 0.5F);
            addArc(x + radius, y + h - radius, kPi * 0.5F, kPi);
            addArc(x + radius, y + radius, kPi, kPi * 1.5F);

            QSGGeometry::Point2D center{};
            center.set(cx, cy);
            for (std::size_t i = 0; i < ring.size(); ++i) {
                verts.push_back(center);
                verts.push_back(ring[i]);
                verts.push_back(ring[(i + 1U) % ring.size()]);
            }
        }

    } // namespace

    CSelectionOverlayItem::CSelectionOverlayItem(QQuickItem* parent) : QQuickItem(parent) {
        setFlag(ItemHasContents, true);
    }

    void CSelectionOverlayItem::setRectangles(const QVariantList& value) {
        mRectangles = value;
        Q_EMIT rectanglesChanged();
        update();
    }

    void CSelectionOverlayItem::setFillColor(const QColor& value) {
        if (mFillColor == value)
            return;
        mFillColor = value;
        Q_EMIT fillColorChanged();
        update();
    }

    void CSelectionOverlayItem::setCornerRadius(double value) {
        if (qFuzzyCompare(mCornerRadius, value))
            return;
        mCornerRadius = value;
        Q_EMIT cornerRadiusChanged();
        update();
    }

    void CSelectionOverlayItem::geometryChange(const QRectF& newGeometry, const QRectF& oldGeometry) {
        QQuickItem::geometryChange(newGeometry, oldGeometry);
        if (newGeometry.size() != oldGeometry.size())
            update();
    }

    QSGNode* CSelectionOverlayItem::updatePaintNode(QSGNode* oldNode, UpdatePaintNodeData* data) {
        Q_UNUSED(data);
        auto* node = static_cast<QSGGeometryNode*>(oldNode);
        if (node == nullptr) {
            node      = new QSGGeometryNode();
            auto* mat = new QSGFlatColorMaterial();
            mat->setColor(mFillColor);
            node->setMaterial(mat);
            node->setFlag(QSGNode::OwnsMaterial);
        } else {
            auto* mat = static_cast<QSGFlatColorMaterial*>(node->material());
            if (mat->color() != mFillColor) {
                mat->setColor(mFillColor);
                node->markDirty(QSGNode::DirtyMaterial);
            }
        }

        std::vector<QSGGeometry::Point2D> verts;
        const float                       radius = static_cast<float>(mCornerRadius);
        for (const QVariant& v : mRectangles) {
            if (v.canConvert<QRectF>()) {
                const QRectF r = v.toRectF();
                appendRoundedRect(verts, static_cast<float>(r.x()), static_cast<float>(r.y()), static_cast<float>(r.width()), static_cast<float>(r.height()), radius);
            } else if (v.typeId() == QMetaType::QVariantMap) {
                const QVariantMap m = v.toMap();
                appendRoundedRect(verts, static_cast<float>(m.value(QStringLiteral("x")).toDouble()), static_cast<float>(m.value(QStringLiteral("y")).toDouble()),
                                  static_cast<float>(m.value(QStringLiteral("width")).toDouble()), static_cast<float>(m.value(QStringLiteral("height")).toDouble()), radius);
            }
        }

        QSGGeometry* geom = node->geometry();
        if (geom == nullptr) {
            geom = new QSGGeometry(QSGGeometry::defaultAttributes_Point2D(), static_cast<int>(verts.size()));
            geom->setDrawingMode(QSGGeometry::DrawTriangles);
            node->setGeometry(geom);
            node->setFlag(QSGNode::OwnsGeometry);
        } else {
            geom->allocate(static_cast<int>(verts.size()));
        }
        if (!verts.empty()) {
            auto* dst = geom->vertexDataAsPoint2D();
            for (std::size_t i = 0; i < verts.size(); ++i)
                dst[i] = verts[i];
        }
        node->markDirty(QSGNode::DirtyGeometry);
        return node;
    }

} // namespace loaf
