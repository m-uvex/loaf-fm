#include "loaf/annotations.h"

#include <QBuffer>
#include <QColor>
#include <QFile>
#include <QFileInfo>
#include <QFont>
#include <QFontMetricsF>
#include <QImage>
#include <QImageReader>
#include <QImageWriter>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPageSize>
#include <QPainter>
#include <QPainterPath>
#include <QPdfWriter>
#include <QSaveFile>
#include <QTransform>
#include <cmath>

namespace {

// Text is laid out at this size and scaled, so it wraps and measures the
// same at every zoom level and in the saved file.
constexpr int kTextBase = 100;

QFont textFont()
{
    QFont f(QStringLiteral("sans-serif"));
    f.setStyleHint(QFont::SansSerif);
    f.setPixelSize(kTextBase);
    f.setHintingPreference(QFont::PreferNoHinting);
    return f;
}

QVector<QPointF> pointsOf(const QJsonObject &item, const QSizeF &size)
{
    const QJsonArray p = item.value(QStringLiteral("p")).toArray();
    QVector<QPointF> out;
    out.reserve(p.size() / 2);
    for (int i = 0; i + 1 < p.size(); i += 2)
        out.append(QPointF(p.at(i).toDouble() * size.width(), p.at(i + 1).toDouble() * size.height()));
    return out;
}

// Freehand points joined through their midpoints, for smooth strokes.
QPainterPath smoothPath(const QVector<QPointF> &pts)
{
    QPainterPath path(pts.first());
    if (pts.size() == 1) {
        path.lineTo(pts.first() + QPointF(0.01, 0));
        return path;
    }
    for (int i = 1; i + 1 < pts.size(); ++i)
        path.quadTo(pts.at(i), (pts.at(i) + pts.at(i + 1)) / 2);
    path.lineTo(pts.last());
    return path;
}

// The Exif block (APP1) of a JPEG with its orientation reset to upright,
// or nothing when there is none.
QByteArray uprightExif(const QByteArray &jpeg)
{
    int at = 2;
    while (at + 4 <= jpeg.size() && uchar(jpeg.at(at)) == 0xFF) {
        const uchar marker = uchar(jpeg.at(at + 1));
        if (marker == 0xDA)
            break;
        const int len = (uchar(jpeg.at(at + 2)) << 8) | uchar(jpeg.at(at + 3));
        if (len < 2 || at + 2 + len > jpeg.size())
            break;
        if (marker == 0xE1 && jpeg.mid(at + 4, 6) == QByteArray("Exif\0\0", 6)) {
            QByteArray block = jpeg.mid(at, len + 2);
            const int tiff = 10;
            if (block.size() < tiff + 8)
                return {};
            const bool little = block.at(tiff) == 'I';
            auto u16 = [&](int o) -> int {
                if (o < 0 || o + 2 > block.size())
                    return 0;
                const uchar a = uchar(block.at(o)), b = uchar(block.at(o + 1));
                return little ? (b << 8 | a) : (a << 8 | b);
            };
            const quint32 ifd = little ? (quint32(u16(tiff + 6)) << 16 | quint32(u16(tiff + 4)))
                                       : (quint32(u16(tiff + 4)) << 16 | quint32(u16(tiff + 6)));
            if (ifd > quint32(block.size()))
                return block;
            const int dir = tiff + int(ifd);
            const int count = u16(dir);
            for (int i = 0; i < count; ++i) {
                const int entry = dir + 2 + i * 12;
                if (entry + 12 > block.size())
                    break;
                if (u16(entry) == 0x0112) {
                    block[entry + 8] = little ? 1 : 0;
                    block[entry + 9] = little ? 0 : 1;
                }
            }
            return block;
        }
        at += 2 + len;
    }
    return {};
}

QString str(rust::Str s)
{
    return QString::fromUtf8(s.data(), qsizetype(s.size()));
}

rust::String toRustString(const QString &s)
{
    const QByteArray utf8 = s.toUtf8();
    return rust::String(utf8.constData(), std::size_t(utf8.size()));
}

} // namespace

namespace loaf {

void paintAnnotations(QPainter &painter, const QSizeF &size, const QJsonArray &items)
{
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setRenderHint(QPainter::TextAntialiasing);
    for (const QJsonValue &value : items) {
        const QJsonObject item = value.toObject();
        const QString type = item.value(QStringLiteral("t")).toString();
        const QVector<QPointF> pts = pointsOf(item, size);
        if (pts.isEmpty())
            continue;
        QColor color(item.value(QStringLiteral("c")).toString());
        if (!color.isValid())
            color = Qt::red;
        const qreal width = std::max(0.1, item.value(QStringLiteral("w")).toDouble(0.004) * size.width());

        painter.save();
        if (type == QLatin1String("text")) {
            const qreal scale = item.value(QStringLiteral("fs")).toDouble(0.03) * size.width() / kTextBase;
            painter.translate(pts.first());
            painter.rotate(-90 * item.value(QStringLiteral("r")).toInt());
            painter.scale(item.value(QStringLiteral("fx")).toBool() ? -scale : scale,
                          item.value(QStringLiteral("fy")).toBool() ? -scale : scale);
            painter.setFont(textFont());
            painter.setPen(color);
            painter.drawText(QRectF(0, 0, 100000, 100000),
                             Qt::AlignLeft | Qt::AlignTop | Qt::TextDontClip,
                             item.value(QStringLiteral("s")).toString());
            painter.restore();
            continue;
        }

        QPen pen(color, width, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin);
        if (type == QLatin1String("hl")) {
            color.setAlphaF(0.4f);
            pen.setColor(color);
            pen.setCapStyle(Qt::FlatCap);
        }
        painter.setPen(pen);
        painter.setBrush(Qt::NoBrush);
        const QPointF a = pts.first();
        const QPointF b = pts.last();
        if (type == QLatin1String("pen") || type == QLatin1String("hl")) {
            painter.drawPath(smoothPath(pts));
        } else if (type == QLatin1String("rect")) {
            painter.drawRect(QRectF(a, b).normalized());
        } else if (type == QLatin1String("ellipse")) {
            painter.drawEllipse(QRectF(a, b).normalized());
        } else if (type == QLatin1String("line")) {
            painter.drawLine(a, b);
        } else if (type == QLatin1String("arrow")) {
            painter.drawLine(a, b);
            const qreal len = std::hypot(b.x() - a.x(), b.y() - a.y());
            const qreal head = std::min(len, width * 4.5);
            const qreal angle = std::atan2(b.y() - a.y(), b.x() - a.x());
            for (const qreal side : {-0.5, 0.5}) {
                painter.drawLine(b, b - QPointF(std::cos(angle + side) * head, std::sin(angle + side) * head));
            }
        }
        painter.restore();
    }
}

QString saveEditedImage(const QString &src, const QString &dest, const QString &specJson)
{
    const QJsonObject spec = QJsonDocument::fromJson(specJson.toUtf8()).object();
    QImageReader reader(src);
    reader.setAutoTransform(true);
    QImage image = reader.read();
    if (image.isNull())
        return reader.errorString();

    const QByteArray format = QFileInfo(dest).suffix().toLower().toLatin1();
    if (!QImageWriter::supportedImageFormats().contains(format))
        return QObject::tr("Can't write %1 images").arg(QString::fromLatin1(format).toUpper());

    // Painting needs a true-color image; edits without markup keep the
    // original pixels.
    const QJsonArray items = spec.value(QStringLiteral("items")).toArray();
    if (!items.isEmpty()) {
        image = image.convertToFormat(image.hasAlphaChannel() ? QImage::Format_ARGB32_Premultiplied
                                                              : QImage::Format_RGB32);
        QPainter painter(&image);
        paintAnnotations(painter, image.size(), items);
    }

    const QJsonArray crop = spec.value(QStringLiteral("crop")).toArray();
    if (crop.size() == 4) {
        const QRect rect = QRectF(crop.at(0).toDouble() * image.width(), crop.at(1).toDouble() * image.height(),
                                  crop.at(2).toDouble() * image.width(), crop.at(3).toDouble() * image.height())
                               .toRect()
                               .intersected(image.rect());
        if (rect.isEmpty())
            return QObject::tr("The crop is empty");
        image = image.copy(rect);
    }

    QTransform transform;
    transform.scale(spec.value(QStringLiteral("fh")).toBool() ? -1 : 1,
                    spec.value(QStringLiteral("fv")).toBool() ? -1 : 1);
    transform.rotate(90 * (spec.value(QStringLiteral("rot")).toInt() % 4));
    if (!transform.isIdentity())
        image = image.transformed(transform);

    const bool jpeg = format == "jpg" || format == "jpeg";
    QByteArray data;
    {
        QBuffer buffer(&data);
        buffer.open(QIODevice::WriteOnly);
        QImageWriter writer(&buffer, format);
        if (jpeg)
            writer.setQuality(95);
        if (!writer.write(image))
            return writer.errorString();
    }
    if (jpeg) {
        // Keep the photo's date, camera and location.
        QFile original(src);
        if (original.open(QIODevice::ReadOnly)) {
            const QByteArray head = original.read(256 * 1024);
            if (head.startsWith("\xFF\xD8"))
                data.insert(2, uprightExif(head));
        }
    }

    QSaveFile file(dest);
    if (!file.open(QIODevice::WriteOnly) || file.write(data) != data.size() || !file.commit())
        return file.errorString();
    return {};
}

rust::String annotation_pdf(rust::Str dest, rust::Str pagesJson)
{
    const QJsonArray pages = QJsonDocument::fromJson(str(pagesJson).toUtf8()).array();
    QPdfWriter writer(str(dest));
    writer.setResolution(72);
    writer.setPageMargins(QMarginsF(0, 0, 0, 0));
    QPainter painter;
    for (int i = 0; i < pages.size(); ++i) {
        const QJsonObject page = pages.at(i).toObject();
        const QSizeF size(page.value(QStringLiteral("w")).toDouble(), page.value(QStringLiteral("h")).toDouble());
        writer.setPageSize(QPageSize(size, QPageSize::Point, QString(), QPageSize::ExactMatch));
        writer.setPageMargins(QMarginsF(0, 0, 0, 0));
        const bool ok = i == 0 ? painter.begin(&writer) : writer.newPage();
        if (!ok)
            return toRustString(QObject::tr("Could not draw the markup"));
        paintAnnotations(painter, size, page.value(QStringLiteral("items")).toArray());
    }
    painter.end();
    return toRustString(QString());
}

bool image_writable(rust::Str path)
{
    return QImageWriter::supportedImageFormats().contains(QFileInfo(str(path)).suffix().toLower().toLatin1());
}

} // namespace loaf

AnnotationCanvas::AnnotationCanvas(QQuickItem *parent)
    : QQuickPaintedItem(parent)
{
    setAntialiasing(true);
}

void AnnotationCanvas::setItems(const QString &json)
{
    if (json == m_json)
        return;
    m_json = json;
    m_items = QJsonDocument::fromJson(json.toUtf8()).array();
    Q_EMIT itemsChanged();
    update();
}

void AnnotationCanvas::paint(QPainter *painter)
{
    loaf::paintAnnotations(*painter, size(), m_items);
}

QSizeF AnnotationCanvas::textSize(const QString &text, qreal fontSize, qreal pageAspect) const
{
    const QRectF box = QFontMetricsF(textFont()).boundingRect(QRectF(0, 0, 100000, 100000),
                                                              Qt::AlignLeft | Qt::AlignTop, text);
    const qreal scale = fontSize / kTextBase;
    return {box.width() * scale, box.height() * scale * pageAspect};
}
