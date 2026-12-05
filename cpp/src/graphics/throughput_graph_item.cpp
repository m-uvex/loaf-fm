#include "throughput_graph_item.hpp"

#include "qsgflatcolormaterial.h"
#include "qsggeometry.h"
#include "qsgnode.h"

#include <algorithm>
#include <vector>

namespace loaf {

    CThroughputGraphItem::CThroughputGraphItem(QQuickItem* parent) : QQuickItem(parent) {
        setFlag(ItemHasContents, true);
    }

    void CThroughputGraphItem::setSamples(const QVariantList& value) {
        mSamples = value;
        Q_EMIT samplesChanged();
        update();
    }

    void CThroughputGraphItem::setLineColor(const QColor& value) {
        if (mLineColor == value)
            return;
        mLineColor = value;
        Q_EMIT lineColorChanged();
        update();
    }

    void CThroughputGraphItem::setFillColor(const QColor& value) {
        if (mFillColor == value)
            return;
        mFillColor = value;
        Q_EMIT fillColorChanged();
        update();
    }

    QSGNode* CThroughputGraphItem::updatePaintNode(QSGNode* oldNode, UpdatePaintNodeData* data) {
        Q_UNUSED(data);
        delete oldNode;
        auto*           root = new QSGNode();

        const qsizetype count = mSamples.size();
        const float     w     = static_cast<float>(width());
        const float     h     = static_cast<float>(height());
        if (count < 2 || w <= 0.0F || h <= 0.0F)
            return root;

        std::vector<double> values;
        values.reserve(static_cast<std::size_t>(count));
        double maxVal = 1.0;
        for (const QVariant& v : mSamples) {
            const double sampleValue = std::max(0.0, v.toDouble());
            values.push_back(sampleValue);
            maxVal = std::max(maxVal, sampleValue);
        }

        const float dx = w / static_cast<float>(count - 1);

        // Filled area under curve
        auto* fillNode = new QSGGeometryNode();
        auto* fillGeom = new QSGGeometry(QSGGeometry::defaultAttributes_Point2D(), static_cast<int>(count * 2));
        fillGeom->setDrawingMode(QSGGeometry::DrawTriangleStrip);
        auto* fillVerts = fillGeom->vertexDataAsPoint2D();
        for (qsizetype i = 0; i < count; ++i) {
            const float x    = static_cast<float>(i) * dx;
            const float norm = static_cast<float>(values[static_cast<std::size_t>(i)] / maxVal);
            const float y    = h - norm * (h - 4.0F) - 2.0F;
            fillVerts[i * 2].set(x, h);
            fillVerts[i * 2 + 1].set(x, y);
        }
        fillNode->setGeometry(fillGeom);
        fillNode->setFlag(QSGNode::OwnsGeometry);
        auto* fillMat = new QSGFlatColorMaterial();
        fillMat->setColor(mFillColor);
        fillNode->setMaterial(fillMat);
        fillNode->setFlag(QSGNode::OwnsMaterial);
        root->appendChildNode(fillNode);

        // Stroke line
        auto* lineNode = new QSGGeometryNode();
        auto* lineGeom = new QSGGeometry(QSGGeometry::defaultAttributes_Point2D(), static_cast<int>(count));
        lineGeom->setDrawingMode(QSGGeometry::DrawLineStrip);
        lineGeom->setLineWidth(2.0F);
        auto* lineVerts = lineGeom->vertexDataAsPoint2D();
        for (qsizetype i = 0; i < count; ++i) {
            const float x    = static_cast<float>(i) * dx;
            const float norm = static_cast<float>(values[static_cast<std::size_t>(i)] / maxVal);
            const float y    = h - norm * (h - 4.0F) - 2.0F;
            lineVerts[i].set(x, y);
        }
        lineNode->setGeometry(lineGeom);
        lineNode->setFlag(QSGNode::OwnsGeometry);
        auto* lineMat = new QSGFlatColorMaterial();
        lineMat->setColor(mLineColor);
        lineNode->setMaterial(lineMat);
        lineNode->setFlag(QSGNode::OwnsMaterial);
        root->appendChildNode(lineNode);

        return root;
    }

} // namespace loaf
