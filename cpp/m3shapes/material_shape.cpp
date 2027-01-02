#include "m3shapes/material_shape.h"

#include <QQuickWindow>
#include <QSGGeometry>
#include <QSGGeometryNode>
#include <QSGVertexColorMaterial>
#include <algorithm>
#include <cmath>
#include <vector>

namespace m3shapes {

namespace {

using Vec2 = detail::ShapePoint;

struct Rgba8
{
    uchar r = 0;
    uchar g = 0;
    uchar b = 0;
    uchar a = 0;
};

inline void setVertexColor(QSGGeometry::ColoredPoint2D &v, Rgba8 c) noexcept
{
    v.r = c.r;
    v.g = c.g;
    v.b = c.b;
    v.a = c.a;
}

Rgba8 premultiply(const QColor &c)
{
    const float a = std::clamp(static_cast<float>(c.alphaF()), 0.0f, 1.0f);
    const float r = std::clamp(static_cast<float>(c.redF()), 0.0f, 1.0f) * a;
    const float g = std::clamp(static_cast<float>(c.greenF()), 0.0f, 1.0f) * a;
    const float b = std::clamp(static_cast<float>(c.blueF()), 0.0f, 1.0f) * a;
    return Rgba8{
        static_cast<uchar>(std::lround(r * 255.0f)),
        static_cast<uchar>(std::lround(g * 255.0f)),
        static_cast<uchar>(std::lround(b * 255.0f)),
        static_cast<uchar>(std::lround(a * 255.0f))
    };
}

void sampleCubics(const std::vector<Cubic> &cubics, float w, float h, std::vector<Vec2> &pts)
{
    pts.clear();
    if (cubics.empty())
        return;

    constexpr int kSamplesPerCubic = 8;
    pts.reserve(cubics.size() * kSamplesPerCubic);

    auto appendPoint = [&](float nx, float ny) {
        const float px = nx * w;
        const float py = ny * h;
        if (!pts.empty()) {
            const float dx = px - pts.back().x;
            const float dy = py - pts.back().y;
            if (dx * dx + dy * dy < 0.04f)
                return;
        }
        pts.push_back(Vec2{px, py});
    };

    for (const Cubic &c : cubics) {
        if (c.zeroLength())
            continue;
        for (int s = 0; s < kSamplesPerCubic; ++s) {
            const float t = static_cast<float>(s) / static_cast<float>(kSamplesPerCubic);
            const QPointF p = c.pointOnCurve(t);
            appendPoint(static_cast<float>(p.x()), static_cast<float>(p.y()));
        }
    }

    if (pts.size() > 2) {
        const float dx = pts.front().x - pts.back().x;
        const float dy = pts.front().y - pts.back().y;
        if (dx * dx + dy * dy < 0.04f)
            pts.pop_back();
    }
}

float signedPolygonArea(const std::vector<Vec2> &pts)
{
    const size_t n = pts.size();
    if (n < 3)
        return 0.0f;
    double sum = 0.0;
    for (size_t i = 0; i < n; ++i) {
        const Vec2 &p0 = pts[i];
        const Vec2 &p1 = pts[(i + 1) % n];
        sum += static_cast<double>(p0.x) * static_cast<double>(p1.y)
             - static_cast<double>(p1.x) * static_cast<double>(p0.y);
    }
    return static_cast<float>(0.5 * sum);
}

void computeOutwardMiterNormals(const std::vector<Vec2> &pts, float windingSign,
                                std::vector<Vec2> &edgeNormals, std::vector<Vec2> &vertexNormals)
{
    const size_t n = pts.size();
    edgeNormals.resize(n);
    for (size_t i = 0; i < n; ++i) {
        const Vec2 &p0 = pts[i];
        const Vec2 &p1 = pts[(i + 1) % n];
        const float dx = p1.x - p0.x;
        const float dy = p1.y - p0.y;
        const float len = std::hypot(dx, dy);
        if (len > 1e-4f) {
            edgeNormals[i] = Vec2{(dy / len) * windingSign, (-dx / len) * windingSign};
        } else {
            edgeNormals[i] = Vec2{0.0f, 0.0f};
        }
    }

    vertexNormals.resize(n);
    for (size_t i = 0; i < n; ++i) {
        const Vec2 &n0 = edgeNormals[(i + n - 1) % n];
        const Vec2 &n1 = edgeNormals[i];
        float mx = n0.x + n1.x;
        float my = n0.y + n1.y;
        const float mlen = std::hypot(mx, my);
        if (mlen > 1e-4f) {
            mx /= mlen;
            my /= mlen;
            const float dot = mx * n1.x + my * n1.y;
            const float miterScale = std::clamp(dot > 0.25f ? (1.0f / dot) : 1.0f, 0.5f, 1.75f);
            vertexNormals[i] = Vec2{mx * miterScale, my * miterScale};
        } else {
            vertexNormals[i] = n1;
        }
    }
}

bool computeStarCenter(const std::vector<Vec2> &pts, float windingSign, Vec2 &outCenter)
{
    const size_t n = pts.size();
    if (n < 3)
        return false;
    double sx = 0.0;
    double sy = 0.0;
    for (const Vec2 &p : pts) {
        sx += static_cast<double>(p.x);
        sy += static_cast<double>(p.y);
    }
    const Vec2 center{static_cast<float>(sx / static_cast<double>(n)),
                      static_cast<float>(sy / static_cast<double>(n))};
    for (size_t i = 0; i < n; ++i) {
        const Vec2 &a = pts[i];
        const Vec2 &b = pts[(i + 1) % n];
        const float cross = ((a.x - center.x) * (b.y - center.y) - (a.y - center.y) * (b.x - center.x)) * windingSign;
        if (cross <= 1e-4f)
            return false;
    }
    outCenter = center;
    return true;
}

bool pointInTriangle(Vec2 p, Vec2 a, Vec2 b, Vec2 c)
{
    const float c1 = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    const float c2 = (c.x - b.x) * (p.y - b.y) - (c.y - b.y) * (p.x - b.x);
    const float c3 = (a.x - c.x) * (p.y - c.y) - (a.y - c.y) * (p.x - c.x);
    const bool hasNeg = (c1 < -1e-4f) || (c2 < -1e-4f) || (c3 < -1e-4f);
    const bool hasPos = (c1 > 1e-4f) || (c2 > 1e-4f) || (c3 > 1e-4f);
    return !(hasNeg && hasPos);
}

void triangulatePolygon(const std::vector<Vec2> &pts, float windingSign,
                        std::vector<uint32_t> &indices, std::vector<uint32_t> &V)
{
    indices.clear();
    const size_t n = pts.size();
    if (n < 3)
        return;
    indices.reserve((n - 2) * 3);

    V.resize(n);
    for (size_t i = 0; i < n; ++i)
        V[i] = static_cast<uint32_t>(i);

    size_t count = n;
    size_t guard = 2 * count;
    for (size_t v = count - 1; count > 2;) {
        if (guard-- == 0) {
            // Fallback to fan from vertex 0 if a degenerate self-touching morph frame occurs
            for (size_t i = 1; i + 1 < count; ++i) {
                indices.push_back(V[0]);
                indices.push_back(V[i]);
                indices.push_back(V[i + 1]);
            }
            break;
        }

        const size_t u = (v >= count) ? 0 : v;
        v = (u + 1) % count;
        const size_t w = (v + 1) % count;

        const Vec2 &A = pts[V[u]];
        const Vec2 &B = pts[V[v]];
        const Vec2 &C = pts[V[w]];

        const float cross = ((B.x - A.x) * (C.y - A.y) - (B.y - A.y) * (C.x - A.x)) * windingSign;
        if (cross < 1e-4f)
            continue;

        bool ear = true;
        for (size_t p = 0; p < count; ++p) {
            if (p == u || p == v || p == w)
                continue;
            if (pointInTriangle(pts[V[p]], A, B, C)) {
                ear = false;
                break;
            }
        }

        if (ear) {
            indices.push_back(V[u]);
            indices.push_back(V[v]);
            indices.push_back(V[w]);
            V.erase(V.begin() + static_cast<std::ptrdiff_t>(v));
            --count;
            guard = 2 * count;
        }
    }
}

void updateQuadStripColors(QSGGeometry::ColoredPoint2D *vtx, size_t &idx, size_t n, Rgba8 colA, Rgba8 colB)
{
    for (size_t i = 0; i < n; ++i) {
        setVertexColor(vtx[idx++], colA);
        setVertexColor(vtx[idx++], colB);
        setVertexColor(vtx[idx++], colB);
        setVertexColor(vtx[idx++], colA);
        setVertexColor(vtx[idx++], colB);
        setVertexColor(vtx[idx++], colA);
    }
}

} // namespace

MaterialShape::MaterialShape(QQuickItem *parent)
    : QQuickItem(parent)
{
    setFlag(ItemHasContents, true);
    setImplicitWidth(m_implicitSize);
    setImplicitHeight(m_implicitSize);

    m_anim.setStartValue(0.0);
    m_anim.setEndValue(1.0);
    m_anim.setDuration(m_animationDuration);
    m_anim.setEasingCurve(m_animationEasing);
    connect(&m_anim, &QVariantAnimation::valueChanged, this, [this](const QVariant &value) {
        m_morphProgress = value.toReal();
        m_geometryDirty = true;
        Q_EMIT morphProgressChanged();
        update();
    });
}

void MaterialShape::setShape(Shape newShape)
{
    if (m_shape == newShape)
        return;

    const Shape prevTarget = m_shape;
    m_shape = newShape;
    Q_EMIT shapeChanged();

    if (!isComponentComplete() || m_animationDuration <= 0) {
        m_anim.stop();
        if (m_fromShape != newShape) {
            m_fromShape = newShape;
            Q_EMIT fromShapeChanged();
        }
        if (m_toShape != newShape) {
            m_toShape = newShape;
            Q_EMIT toShapeChanged();
        }
        if (!qFuzzyCompare(m_morphProgress, 1.0)) {
            m_morphProgress = 1.0;
            Q_EMIT morphProgressChanged();
        }
        m_morphDirty = true;
        m_geometryDirty = true;
        update();
        return;
    }

    // Smoothly reverse if interrupted mid-morph back toward m_fromShape
    if (m_anim.state() == QAbstractAnimation::Running && newShape == m_fromShape && m_toShape == prevTarget) {
        m_anim.stop();
        std::swap(m_fromShape, m_toShape);
        Q_EMIT fromShapeChanged();
        Q_EMIT toShapeChanged();
        m_morphDirty = true;
        m_geometryDirty = true;
        const qreal startProg = std::clamp(1.0 - m_morphProgress, 0.0, 1.0);
        m_morphProgress = startProg;
        m_anim.setStartValue(startProg);
        m_anim.setEndValue(1.0);
        m_anim.setDuration(std::max(1, static_cast<int>(std::lround(m_animationDuration * (1.0 - startProg)))));
        m_anim.setEasingCurve(m_animationEasing);
        m_anim.start();
        return;
    }

    m_anim.stop();
    m_fromShape = prevTarget;
    m_toShape = newShape;
    m_morphDirty = true;
    m_geometryDirty = true;
    Q_EMIT fromShapeChanged();
    Q_EMIT toShapeChanged();

    m_morphProgress = 0.0;
    Q_EMIT morphProgressChanged();
    m_anim.setStartValue(0.0);
    m_anim.setEndValue(1.0);
    m_anim.setDuration(m_animationDuration);
    m_anim.setEasingCurve(m_animationEasing);
    m_anim.start();
}

void MaterialShape::setFromShape(Shape shape)
{
    if (m_fromShape == shape)
        return;
    m_fromShape = shape;
    m_morphDirty = true;
    m_geometryDirty = true;
    Q_EMIT fromShapeChanged();
    update();
}

void MaterialShape::setToShape(Shape shape)
{
    if (m_toShape == shape)
        return;
    m_toShape = shape;
    m_morphDirty = true;
    m_geometryDirty = true;
    Q_EMIT toShapeChanged();
    update();
}

void MaterialShape::setMorphProgress(qreal progress)
{
    const qreal clamped = std::clamp(progress, qreal(0.0), qreal(1.0));
    if (qFuzzyCompare(m_morphProgress, clamped))
        return;
    m_anim.stop();
    m_morphProgress = clamped;
    m_geometryDirty = true;
    Q_EMIT morphProgressChanged();
    update();
}

void MaterialShape::setColor(const QColor &color)
{
    if (m_color == color)
        return;
    m_color = color;
    Q_EMIT colorChanged();
    update();
}

void MaterialShape::setImplicitSize(qreal size)
{
    if (qFuzzyCompare(m_implicitSize, size))
        return;
    m_implicitSize = size;
    setImplicitWidth(size);
    setImplicitHeight(size);
    Q_EMIT implicitSizeChanged();
}

void MaterialShape::setStrokeColor(const QColor &color)
{
    if (m_strokeColor == color)
        return;
    m_strokeColor = color;
    Q_EMIT strokeColorChanged();
    update();
}

void MaterialShape::setStrokeWidth(qreal width)
{
    if (qFuzzyCompare(m_strokeWidth, width))
        return;
    m_strokeWidth = width;
    m_geometryDirty = true;
    Q_EMIT strokeWidthChanged();
    update();
}

void MaterialShape::setAnimationDuration(int duration)
{
    if (m_animationDuration == duration)
        return;
    m_animationDuration = duration;
    Q_EMIT animationDurationChanged();
}

void MaterialShape::setAnimationEasing(const QEasingCurve &easing)
{
    if (m_animationEasing == easing)
        return;
    m_animationEasing = easing;
    Q_EMIT animationEasingChanged();
}

void MaterialShape::componentComplete()
{
    QQuickItem::componentComplete();
    update();
}

void MaterialShape::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry)
{
    QQuickItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size()) {
        m_geometryDirty = true;
        update();
    }
}

void MaterialShape::rebuildMorph()
{
    if (!m_morphDirty)
        return;
    const RoundedPolygon &startPoly = MaterialShapes::get(static_cast<ShapeType>(m_fromShape));
    const RoundedPolygon &endPoly = MaterialShapes::get(static_cast<ShapeType>(m_toShape));
    m_morph = Morph(startPoly, endPoly);
    m_morphDirty = false;
}

QSGNode *MaterialShape::updatePaintNode(QSGNode *oldNode, UpdatePaintNodeData *)
{
    const float w = static_cast<float>(width());
    const float h = static_cast<float>(height());
    const bool hasStroke = m_strokeWidth > 0.0 && m_strokeColor.alpha() > 0;
    if (w <= 0.0f || h <= 0.0f || (m_color.alpha() == 0 && !hasStroke)) {
        m_geometryDirty = true;
        delete oldNode;
        return nullptr;
    }

    const float dpr = window() ? static_cast<float>(window()->effectiveDevicePixelRatio()) : 1.0f;
    const Rgba8 fillCol = premultiply(m_color);
    const Rgba8 transparentCol{0, 0, 0, 0};

    auto *node = static_cast<QSGGeometryNode *>(oldNode);
    const bool canUpdateColorsInPlace = node != nullptr
        && !m_geometryDirty
        && m_cachedHasStroke == hasStroke
        && m_cachedWidth == w
        && m_cachedHeight == h
        && m_cachedDpr == dpr
        && m_cachedVertexCount > 0
        && node->geometry()->vertexCount() == static_cast<int>(m_cachedVertexCount);

    if (canUpdateColorsInPlace) {
        QSGGeometry::ColoredPoint2D *vtx = node->geometry()->vertexDataAsColoredPoint2D();
        for (size_t i = 0; i < m_cachedFillVertexCount; ++i)
            setVertexColor(vtx[i], fillCol);
        size_t idx = m_cachedFillVertexCount;
        if (!hasStroke) {
            updateQuadStripColors(vtx, idx, m_cachedRingPointCount, fillCol, transparentCol);
        } else {
            const Rgba8 strokeCol = premultiply(m_strokeColor);
            updateQuadStripColors(vtx, idx, m_cachedRingPointCount, fillCol, strokeCol);
            updateQuadStripColors(vtx, idx, m_cachedRingPointCount, strokeCol, strokeCol);
            updateQuadStripColors(vtx, idx, m_cachedRingPointCount, strokeCol, transparentCol);
        }
        node->markDirty(QSGNode::DirtyGeometry);
        return node;
    }

    const std::vector<Cubic> *cubicsPtr = nullptr;
    if (m_fromShape == m_toShape || m_morphProgress >= 0.999) {
        cubicsPtr = &MaterialShapes::get(static_cast<ShapeType>(m_toShape)).cubics();
    } else if (m_morphProgress <= 0.001) {
        cubicsPtr = &MaterialShapes::get(static_cast<ShapeType>(m_fromShape)).cubics();
    } else {
        rebuildMorph();
        m_activeCubics = m_morph.asCubics(static_cast<float>(m_morphProgress));
        cubicsPtr = &m_activeCubics;
    }

    sampleCubics(*cubicsPtr, w, h, m_basePts);
    const size_t n = m_basePts.size();
    if (n < 3) {
        m_geometryDirty = true;
        delete oldNode;
        return nullptr;
    }

    const float area = signedPolygonArea(m_basePts);
    const float windingSign = (area >= 0.0f) ? 1.0f : -1.0f;
    computeOutwardMiterNormals(m_basePts, windingSign, m_edgeNormals, m_vertexNormals);

    const float aa = 1.0f / std::max(1.0f, dpr);
    const float strokeW = hasStroke ? static_cast<float>(m_strokeWidth) : 0.0f;

    m_innerPts.resize(n);
    m_outerPts.resize(n);
    for (size_t i = 0; i < n; ++i) {
        m_innerPts[i] = Vec2{
            m_basePts[i].x - m_vertexNormals[i].x * (0.5f * aa + strokeW),
            m_basePts[i].y - m_vertexNormals[i].y * (0.5f * aa + strokeW)
        };
        m_outerPts[i] = Vec2{
            m_basePts[i].x + m_vertexNormals[i].x * (0.5f * aa),
            m_basePts[i].y + m_vertexNormals[i].y * (0.5f * aa)
        };
    }

    Vec2 starCenter{};
    const bool useStarFan = computeStarCenter(m_innerPts, windingSign, starCenter);
    size_t fillVertexCount = 0;
    if (useStarFan) {
        fillVertexCount = n * 3;
    } else {
        triangulatePolygon(m_innerPts, windingSign, m_fillIndices, m_earVerts);
        fillVertexCount = m_fillIndices.size();
    }

    const size_t skirtTriCount = hasStroke ? (n * 6) : (n * 2);
    const size_t totalVertices = fillVertexCount + skirtTriCount * 3;

    if (!node) {
        node = new QSGGeometryNode();
        auto *geom = new QSGGeometry(QSGGeometry::defaultAttributes_ColoredPoint2D(),
                                     static_cast<int>(totalVertices));
        geom->setDrawingMode(QSGGeometry::DrawTriangles);
        node->setGeometry(geom);
        node->setFlag(QSGNode::OwnsGeometry);

        auto *mat = new QSGVertexColorMaterial();
        node->setMaterial(mat);
        node->setFlag(QSGNode::OwnsMaterial);
    } else if (node->geometry()->vertexCount() != static_cast<int>(totalVertices)) {
        node->geometry()->allocate(static_cast<int>(totalVertices));
    }

    QSGGeometry::ColoredPoint2D *vtx = node->geometry()->vertexDataAsColoredPoint2D();
    size_t idx = 0;

    if (useStarFan) {
        for (size_t i = 0; i < n; ++i) {
            const size_t next = (i + 1) % n;
            vtx[idx++].set(starCenter.x, starCenter.y, fillCol.r, fillCol.g, fillCol.b, fillCol.a);
            vtx[idx++].set(m_innerPts[i].x, m_innerPts[i].y, fillCol.r, fillCol.g, fillCol.b, fillCol.a);
            vtx[idx++].set(m_innerPts[next].x, m_innerPts[next].y, fillCol.r, fillCol.g, fillCol.b, fillCol.a);
        }
    } else {
        for (uint32_t vi : m_fillIndices) {
            vtx[idx++].set(m_innerPts[vi].x, m_innerPts[vi].y, fillCol.r, fillCol.g, fillCol.b, fillCol.a);
        }
    }

    auto emitQuadStrip = [&](const std::vector<Vec2> &ringA, Rgba8 colA,
                             const std::vector<Vec2> &ringB, Rgba8 colB) {
        for (size_t i = 0; i < n; ++i) {
            const size_t next = (i + 1) % n;
            vtx[idx++].set(ringA[i].x, ringA[i].y, colA.r, colA.g, colA.b, colA.a);
            vtx[idx++].set(ringB[i].x, ringB[i].y, colB.r, colB.g, colB.b, colB.a);
            vtx[idx++].set(ringB[next].x, ringB[next].y, colB.r, colB.g, colB.b, colB.a);

            vtx[idx++].set(ringA[i].x, ringA[i].y, colA.r, colA.g, colA.b, colA.a);
            vtx[idx++].set(ringB[next].x, ringB[next].y, colB.r, colB.g, colB.b, colB.a);
            vtx[idx++].set(ringA[next].x, ringA[next].y, colA.r, colA.g, colA.b, colA.a);
        }
    };

    if (!hasStroke) {
        emitQuadStrip(m_innerPts, fillCol, m_outerPts, transparentCol);
    } else {
        const Rgba8 strokeCol = premultiply(m_strokeColor);
        m_strokeInnerPts.resize(n);
        m_strokeOuterPts.resize(n);
        for (size_t i = 0; i < n; ++i) {
            m_strokeInnerPts[i] = Vec2{
                m_basePts[i].x - m_vertexNormals[i].x * (strokeW - 0.5f * aa),
                m_basePts[i].y - m_vertexNormals[i].y * (strokeW - 0.5f * aa)
            };
            m_strokeOuterPts[i] = Vec2{
                m_basePts[i].x - m_vertexNormals[i].x * (0.5f * aa),
                m_basePts[i].y - m_vertexNormals[i].y * (0.5f * aa)
            };
        }
        emitQuadStrip(m_innerPts, fillCol, m_strokeInnerPts, strokeCol);
        emitQuadStrip(m_strokeInnerPts, strokeCol, m_strokeOuterPts, strokeCol);
        emitQuadStrip(m_strokeOuterPts, strokeCol, m_outerPts, transparentCol);
    }

    m_cachedHasStroke = hasStroke;
    m_cachedWidth = w;
    m_cachedHeight = h;
    m_cachedDpr = dpr;
    m_cachedFillVertexCount = fillVertexCount;
    m_cachedRingPointCount = n;
    m_cachedVertexCount = totalVertices;
    m_geometryDirty = false;

    node->markDirty(QSGNode::DirtyGeometry);
    return node;
}

} // namespace m3shapes
