#include "qr_code_item.hpp"

#include "qsgflatcolormaterial.h"
#include "qsggeometry.h"
#include "qsgnode.h"

#include <qrencode.h>

#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>

namespace loaf {
    namespace {

        constexpr float kPi = 3.14159265358979323846F;

        void            appendRoundedRect(std::vector<QSGGeometry::Point2D>& verts, float x, float y, float w, float h, float r) {
            const float                       radius = std::min(r, std::min(w, h) * 0.5F);
            const float                       cx     = x + w * 0.5F;
            const float                       cy     = y + h * 0.5F;

            constexpr int                     kSteps = 4;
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
                const auto& a = ring[i];
                const auto& b = ring[(i + 1U) % ring.size()];
                verts.push_back(center);
                verts.push_back(a);
                verts.push_back(b);
            }
        }

        bool inFinder(int x, int y, int n) {
            return (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7);
        }

        void updateColorLayer(QSGGeometryNode* node, const std::vector<QSGGeometry::Point2D>& verts, const QColor& color) {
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

            auto* mat = static_cast<QSGFlatColorMaterial*>(node->material());
            if (mat == nullptr) {
                mat = new QSGFlatColorMaterial();
                mat->setColor(color);
                node->setMaterial(mat);
                node->setFlag(QSGNode::OwnsMaterial);
            } else if (mat->color() != color) {
                mat->setColor(color);
                node->markDirty(QSGNode::DirtyMaterial);
            }
        }

    } // namespace

    CQrCodeItem::CQrCodeItem(QQuickItem* parent) : QQuickItem(parent) {
        setFlag(ItemHasContents, true);
    }

    void CQrCodeItem::setText(const QString& value) {
        if (mText == value)
            return;
        mText = value;
        encodeFromText();
        Q_EMIT textChanged();
        update();
    }

    void CQrCodeItem::setMatrix(const QVariantMap& value) {
        mMatrix     = value;
        mMatrixSize = value.value(QStringLiteral("size")).toInt();
        mMatrixBits = value.value(QStringLiteral("bits")).toString();
        Q_EMIT matrixChanged();
        update();
    }

    void CQrCodeItem::setQuietModules(int value) {
        if (mQuietModules == value)
            return;
        mQuietModules = value;
        Q_EMIT quietModulesChanged();
        update();
    }

    void CQrCodeItem::setModuleColor(const QColor& value) {
        if (mModuleColor == value)
            return;
        mModuleColor = value;
        Q_EMIT moduleColorChanged();
        update();
    }

    void CQrCodeItem::setCardColor(const QColor& value) {
        if (mCardColor == value)
            return;
        mCardColor = value;
        Q_EMIT cardColorChanged();
        update();
    }

    void CQrCodeItem::encodeFromText() {
        mMatrixSize = 0;
        mMatrixBits.clear();
        if (mText.isEmpty())
            return;
        const QByteArray                                      utf8 = mText.toUtf8();
        const std::unique_ptr<QRcode, decltype(&QRcode_free)> qr(QRcode_encodeString(utf8.constData(), 0, QR_ECLEVEL_M, QR_MODE_8, 1), &QRcode_free);
        if (!qr)
            return;
        mMatrixSize = qr->width;
        mMatrixBits.reserve(static_cast<qsizetype>(mMatrixSize) * mMatrixSize);
        for (int i = 0; i < mMatrixSize * mMatrixSize; ++i)
            mMatrixBits.append((qr->data[i] & 1U) != 0U ? QLatin1Char('1') : QLatin1Char('0'));
    }

    void CQrCodeItem::geometryChange(const QRectF& newGeometry, const QRectF& oldGeometry) {
        QQuickItem::geometryChange(newGeometry, oldGeometry);
        if (newGeometry.size() != oldGeometry.size())
            update();
    }

    QSGNode* CQrCodeItem::updatePaintNode(QSGNode* oldNode, UpdatePaintNodeData* data) {
        Q_UNUSED(data);
        QSGNode*         root       = oldNode != nullptr ? oldNode : new QSGNode();
        QSGGeometryNode* moduleNode = nullptr;
        QSGGeometryNode* cutoutNode = nullptr;
        QSGGeometryNode* finderNode = nullptr;
        if (root->childCount() == 3) {
            moduleNode = static_cast<QSGGeometryNode*>(root->childAtIndex(0));
            cutoutNode = static_cast<QSGGeometryNode*>(root->childAtIndex(1));
            finderNode = static_cast<QSGGeometryNode*>(root->childAtIndex(2));
        } else {
            root->removeAllChildNodes();
            moduleNode = new QSGGeometryNode();
            cutoutNode = new QSGGeometryNode();
            finderNode = new QSGGeometryNode();
            root->appendChildNode(moduleNode);
            root->appendChildNode(cutoutNode);
            root->appendChildNode(finderNode);
        }

        const int   n    = mMatrixSize;
        const float side = static_cast<float>(std::min(width(), height()));
        if (n <= 0 || mMatrixBits.size() < static_cast<qsizetype>(n) * n || side <= 0.0F) {
            updateColorLayer(moduleNode, {}, mModuleColor);
            updateColorLayer(cutoutNode, {}, mCardColor);
            updateColorLayer(finderNode, {}, mModuleColor);
            return root;
        }

        const int                         quiet = std::max(0, mQuietModules);
        const float                       total = static_cast<float>(n + 2 * quiet);
        const float                       m     = side / total;
        const float                       offX  = (static_cast<float>(width()) - side) * 0.5F + static_cast<float>(quiet) * m;
        const float                       offY  = (static_cast<float>(height()) - side) * 0.5F + static_cast<float>(quiet) * m;

        std::vector<QSGGeometry::Point2D> moduleVerts;
        std::vector<QSGGeometry::Point2D> cutoutVerts;
        std::vector<QSGGeometry::Point2D> finderInnerVerts;

        const float                       dotRadius = m * 0.36F;
        const float                       inset     = m * 0.06F;
        for (int y = 0; y < n; ++y) {
            for (int x = 0; x < n; ++x) {
                if (inFinder(x, y, n))
                    continue;
                if (mMatrixBits.at(static_cast<qsizetype>(y) * n + x) != QLatin1Char('1'))
                    continue;
                appendRoundedRect(moduleVerts, offX + static_cast<float>(x) * m + inset, offY + static_cast<float>(y) * m + inset, m - 2.0F * inset, m - 2.0F * inset, dotRadius);
            }
        }

        const auto addFinder = [&](float ox, float oy) {
            appendRoundedRect(moduleVerts, ox, oy, 7.0F * m, 7.0F * m, 2.2F * m);
            appendRoundedRect(cutoutVerts, ox + m, oy + m, 5.0F * m, 5.0F * m, 1.5F * m);
            appendRoundedRect(finderInnerVerts, ox + 2.0F * m, oy + 2.0F * m, 3.0F * m, 3.0F * m, 1.0F * m);
        };

        addFinder(offX, offY);
        addFinder(offX + static_cast<float>(n - 7) * m, offY);
        addFinder(offX, offY + static_cast<float>(n - 7) * m);

        updateColorLayer(moduleNode, moduleVerts, mModuleColor);
        updateColorLayer(cutoutNode, cutoutVerts, mCardColor);
        updateColorLayer(finderNode, finderInnerVerts, mModuleColor);
        return root;
    }

} // namespace loaf
