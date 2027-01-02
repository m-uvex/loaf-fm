import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// LoafPopup -- Material 3 Expressive surface popup.
// Rounded elevated surface with spring-ish enter/exit motion and fully
// declarative child content (children are laid out in a ColumnLayout).
Popup {
    id: popup

    property real contentPadding: 10
    property color surfaceColor: theme.submenuEffects ? theme.backdropSurface(theme.menuSurface) : theme.menuSurface
    property color borderColor: theme.outlineAlpha(theme.borderSubtle)
    property real surfaceRadius: theme.radiusL
    // False where the content draws its own surfaces.
    property bool drawSurface: true
    // Distance from the popup's top edge to its first row.
    property real rowInset: contentPadding
    // The filled shadow overlaps the surface and would darken a translucent backing.
    property bool castShadow: !theme.submenuEffects || theme.effectivePanelOpacity >= 1.0

    // Children land in the host ColumnLayout.
    default property alias content: hostColumn.data

    // The host item, exposed so derived popups (e.g. LoafMenu) can alias/extend it.
    property alias contentHost: hostColumn

    padding: contentPadding
    modal: false
    focus: true
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    transformOrigin: Item.Center
    scale: 0.8
    opacity: 0.0

    enter: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
            NumberAnimation { property: "scale"; from: 0.8; to: 1.0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
        }
    }

    exit: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
            NumberAnimation { property: "scale"; from: 1.0; to: 0.85; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
        }
    }

    background: Item {
        id: bgItem
        HoverHandler { id: surfaceHoverHandler }

        Rectangle {
            anchors.fill: parent
            anchors.topMargin: 3
            anchors.bottomMargin: -3
            radius: popup.surfaceRadius
            visible: popup.castShadow && popup.drawSurface
            color: theme.shadow
        }
        Rectangle {
            id: surfaceRect
            anchors.fill: parent
            visible: popup.drawSurface
            radius: popup.surfaceRadius
            color: popup.surfaceColor
            border.color: popup.borderColor
            border.width: 1

            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        }
    }

    contentItem: ColumnLayout {
        id: hostColumn
        spacing: 4
        width: popup.width - 2 * popup.contentPadding

        HoverHandler { id: contentHoverHandler }
    }

    // True while the pointer is over the popup content (used for submenu lifetime).
    property alias contentHovered: contentHoverHandler.hovered
    // The same, counting the padding around the content.
    readonly property bool surfaceHovered: contentHovered || surfaceHoverHandler.hovered

    function winWidth() {
        if (Overlay.overlay && Overlay.overlay.width > 0) return Overlay.overlay.width;
        if (typeof window !== "undefined" && window && window.width > 0) return window.width;
        return 1920;
    }

    function winHeight() {
        if (Overlay.overlay && Overlay.overlay.height > 0) return Overlay.overlay.height;
        if (typeof window !== "undefined" && window && window.height > 0) return window.height;
        return 1080;
    }

    // Open at a scene coordinate (top-left), flipping left/up when it would overflow.
    // The popup must be opened before its size is known (a Popup only creates its
    // contentItem -- and therefore knows its implicit size -- once it is opened),
    // so the clamping is applied right after open().
    property real requestedX: 0
    property real requestedY: 0
    property real flipVerticalOffset: 0

    // The button that opens this popup. A press on it is left to the button,
    // which closes the popup, instead of closing it first and reopening it.
    property Item toggleItem: null
    // Width of the control a dropdown hangs from; 0 when opened at the pointer.
    property real anchorWidth: 0

    function openAt(px, py) {
        popup.requestedX = px;
        popup.requestedY = py;
        popup.reposition();
        popup.open();
        popup.reposition();
    }

    function reposition() {
        var margin = 10;
        var w = popup.width > 0 ? popup.width : (popup.implicitWidth > 0 ? popup.implicitWidth : 200);
        var h = (typeof popup.computeHeight === "function") ? Math.max(popup.computeHeight(), popup.implicitHeight)
            : (popup.height > 0 ? popup.height : (popup.implicitHeight > 0 ? popup.implicitHeight : 120));
        var winW = popup.winWidth();
        var winH = popup.winHeight();

        var tx = popup.requestedX;
        var ty = popup.requestedY;

        // A dropdown lines its right edge up with its control's right edge.
        if (tx + w > winW - margin)
            tx = popup.requestedX + popup.anchorWidth - w;
        if (ty + h > winH - margin)
            ty = popup.requestedY - popup.flipVerticalOffset - h;

        tx = Math.max(margin, Math.min(tx, Math.max(margin, winW - w - margin)));
        ty = Math.max(margin, Math.min(ty, Math.max(margin, winH - h - margin)));

        var origin = popup.toggleItem ? popup.toggleItem.mapToItem(null, 0, 0) : Qt.point(0, 0);
        popup.x = tx - origin.x;
        popup.y = ty - origin.y;
    }

    onOpened: popup.reposition()
    onHeightChanged: if (popup.opened) popup.reposition()

    function openBelow(anchorItem) {
        if (!anchorItem || !anchorItem.mapToItem) return;
        var p = anchorItem.mapToItem(null, 0, anchorItem.height);
        popup.openAt(p.x, p.y);
    }

    function openRightOf(anchorItem) {
        if (!anchorItem || !anchorItem.mapToItem) return;
        var p = anchorItem.mapToItem(null, anchorItem.width, 0);
        popup.openAt(p.x, p.y);
    }

    // Open directly below the anchor with the right edges aligned, for
    // dropdowns hanging off right-side toolbar buttons.
    function openBelowRight(anchorItem, toggle) {
        if (!anchorItem || !anchorItem.mapToItem) return;
        if (toggle) {
            popup.toggleItem = toggle;
            popup.parent = toggle;
            popup.closePolicy = Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent;
        }
        var p = anchorItem.mapToItem(null, anchorItem.width - popup.width, anchorItem.height + 6);
        popup.openAt(p.x, p.y);
    }

    function openAdjacentTo(anchorItem, parentMenu) {
        if (!anchorItem || !anchorItem.mapToItem) return;
        var p = anchorItem.mapToItem(null, 0, 0);
        var winW = popup.winWidth();
        var winH = popup.winHeight();
        var margin = 10;
        var w = popup.width > 0 ? popup.width : (popup.implicitWidth > 0 ? popup.implicitWidth : 200);
        var h = (typeof popup.computeHeight === "function") ? popup.computeHeight()
            : (popup.height > 0 ? popup.height : 120);

        var parentX = parentMenu ? parentMenu.x : p.x;
        var parentW = parentMenu ? parentMenu.width : anchorItem.width;

        // Cascading menus open away from the parent edge in the current
        // layout direction (RTL: to the left, flipping right only if needed).
        var rtl = Qt.application.layoutDirection === Qt.RightToLeft;
        var tx = rtl ? parentX - w + 4 : parentX + parentW - 4;
        if (rtl) {
            if (tx < margin)
                tx = Math.min(winW - w - margin, parentX + parentW - 4);
        } else if (tx + w > winW - margin) {
            tx = Math.max(margin, parentX - w + 4);
        }
        tx = Math.max(margin, Math.min(tx, Math.max(margin, winW - w - margin)));

        var ty = p.y - popup.rowInset;
        if (ty + h > winH - margin) {
            ty = Math.max(margin, winH - h - margin);
        }
        ty = Math.max(margin, ty);

        popup.requestedX = tx;
        popup.requestedY = ty;
        popup.x = tx;
        popup.y = ty;
        popup.open();
        popup.reposition();
    }
}
