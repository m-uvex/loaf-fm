import QtQuick

// LoafQrCode -- draws a QR matrix from the backend in theme colours.
// Finder patterns are rounded squares and data modules are soft rounded dots,
// on a tonal card that keeps dark-on-light contrast in both schemes so
// phone cameras still read it.
Rectangle {
    id: root

    // { size: n, bits: "0101..." } row-major, 1 = dark module.
    property var matrix: ({ size: 0, bits: "" })
    property int quietModules: 2

    readonly property color moduleColor: theme.isDark ? theme.primaryFg : theme.primaryContainerFg
    readonly property color cardColor: theme.isDark ? theme.primaryContainerFg : theme.surfaceContainerLowest

    implicitWidth: 240
    implicitHeight: 240
    radius: theme.radiusXl
    color: cardColor

    Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }

    onMatrixChanged: canvas.requestPaint()
    onModuleColorChanged: canvas.requestPaint()

    Canvas {
        id: canvas
        anchors.fill: parent
        anchors.margins: 14
        antialiasing: true
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        function inFinder(x, y, n) {
            return (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7);
        }

        function roundRect(ctx, x, y, w, h, r) {
            ctx.beginPath();
            ctx.moveTo(x + r, y);
            ctx.arcTo(x + w, y, x + w, y + h, r);
            ctx.arcTo(x + w, y + h, x, y + h, r);
            ctx.arcTo(x, y + h, x, y, r);
            ctx.arcTo(x, y, x + w, y, r);
            ctx.closePath();
        }

        function drawFinder(ctx, ox, oy, m) {
            ctx.fillStyle = root.moduleColor;
            roundRect(ctx, ox, oy, 7 * m, 7 * m, 2.2 * m);
            ctx.fill();
            ctx.fillStyle = root.cardColor;
            roundRect(ctx, ox + m, oy + m, 5 * m, 5 * m, 1.5 * m);
            ctx.fill();
            ctx.fillStyle = root.moduleColor;
            roundRect(ctx, ox + 2 * m, oy + 2 * m, 3 * m, 3 * m, 1.0 * m);
            ctx.fill();
        }

        onPaint: {
            var ctx = getContext("2d");
            ctx.reset();
            var n = root.matrix && root.matrix.size ? root.matrix.size : 0;
            if (n === 0)
                return;
            var bits = root.matrix.bits;
            var total = n + 2 * root.quietModules;
            var m = Math.min(width, height) / total;
            var off = root.quietModules * m + (Math.min(width, height) - total * m) / 2;

            ctx.fillStyle = root.moduleColor;
            var r = m * 0.36;
            var inset = m * 0.06;
            for (var y = 0; y < n; ++y) {
                for (var x = 0; x < n; ++x) {
                    if (bits.charAt(y * n + x) !== "1" || inFinder(x, y, n))
                        continue;
                    roundRect(ctx, off + x * m + inset, off + y * m + inset, m - 2 * inset, m - 2 * inset, r);
                    ctx.fill();
                }
            }
            drawFinder(ctx, off, off, m);
            drawFinder(ctx, off + (n - 7) * m, off, m);
            drawFinder(ctx, off, off + (n - 7) * m, m);
        }
    }
}
