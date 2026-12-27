#pragma once

// Markup for the image and PDF tabs. One painter draws the same items on
// screen, into saved images and into the PDF overlay, so what is saved
// always matches what was drawn.
//
// An item is a JSON object:
//   t   "pen" | "hl" | "line" | "arrow" | "rect" | "ellipse" | "text"
//   c   "#rrggbb"
//   w   stroke width, as a fraction of the page width
//   p   [x0, y0, x1, y1, ...], fractions of the page width and height
//   s   text; fs is its pixel size as a fraction of the page width
//   r, fx, fy  how the page was turned (quarter turns) and mirrored when the
//       text was typed; it is drawn the other way so it reads upright

#include <QJsonArray>
#include <QQuickPaintedItem>
#include <QSizeF>
#include <QString>

#include "rust/cxx.h"

class QPainter;

namespace loaf {

void paintAnnotations(QPainter &painter, const QSizeF &size, const QJsonArray &items);

// Draws `specJson` ({items, crop, rot, fh, fv}) onto the image at `src` and
// writes it to `dest`. Returns an error message, empty on success.
QString saveEditedImage(const QString &src, const QString &dest, const QString &specJson);

// Writes one PDF page per entry of `pagesJson` ([{w, h, items}], sizes in
// points) holding only the markup. Returns an error message.
rust::String annotation_pdf(rust::Str dest, rust::Str pagesJson);

// Whether Qt can write this file's format.
bool image_writable(rust::Str path);

} // namespace loaf

class AnnotationCanvas : public QQuickPaintedItem
{
    Q_OBJECT
    Q_PROPERTY(QString items READ items WRITE setItems NOTIFY itemsChanged)
public:
    explicit AnnotationCanvas(QQuickItem *parent = nullptr);
    QString items() const { return m_json; }
    void setItems(const QString &json);
    void paint(QPainter *painter) override;
    // Pixel size of a text item, as fractions of a page `width` wide.
    Q_INVOKABLE QSizeF textSize(const QString &text, qreal fontSize, qreal pageAspect) const;

Q_SIGNALS:
    void itemsChanged();

private:
    QString m_json;
    QJsonArray m_items;
};
