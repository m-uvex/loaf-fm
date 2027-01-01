import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// LoafDialog -- centered modal Material 3 dialog.
// Note: the `closed()` signal is inherited from Popup (Popup already declares
// opened()/closed()), so it is not re-declared here.
Popup {
    id: dialog

    property string title: ""
    property real dialogWidth: 380
    // Keep tall dialogs inside short windows; the content scrolls instead.
    property real maximumHeight: (typeof window !== "undefined" && window && window.height > 0)
        ? Math.round(window.height - 96) : 720
    // Optional action shown beside the title (e.g. the Properties star).
    property Component titleButton: null

    default property alias content: body.data
    property alias footer: footerBox.data

    width: Math.min(dialogWidth, (typeof window !== "undefined" && window && window.width > 0)
        ? window.width - 48 : dialogWidth)
    height: Math.min(dialogShell.implicitHeight + 2 * padding, maximumHeight)
    padding: 24
    modal: true
    focus: true
    closePolicy: Popup.CloseOnEscape
    anchors.centerIn: Overlay.overlay

    transformOrigin: Item.Center
    // With motion reduced the enter/exit transitions do not run, so the
    // resting values must already be the fully visible ones.
    scale: theme.animate ? 0.9 : 1.0
    opacity: theme.animate ? 0.0 : 1.0

    enter: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation { property: "scale"; from: 0.9; to: 1.0; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
            NumberAnimation { property: "opacity"; from: 0.0; to: 1.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
        }
    }

    exit: Transition {
        enabled: theme.animate
        ParallelAnimation {
            NumberAnimation { property: "scale"; from: 1.0; to: 0.9; duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast }
            NumberAnimation { property: "opacity"; from: 1.0; to: 0.0; duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects }
        }
    }

    Overlay.modal: Rectangle {
        color: theme.scrim
    }

    background: Rectangle {
        radius: theme.radiusXl
        color: theme.surfaceContainerHigh
        border.color: theme.outlineAlpha(theme.borderSubtle)
        border.width: 1

        Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
        Behavior on border.color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
    }

    contentItem: ColumnLayout {
        id: dialogShell
        width: dialog.width - 2 * dialog.padding
        height: dialog.height - 2 * dialog.padding
        spacing: footerBox.children.length > 0 ? 12 : 0

        Flickable {
            id: dialogFlick
            Layout.fillWidth: true
            Layout.fillHeight: true
            implicitHeight: dialogColumn.implicitHeight
            contentWidth: width
            contentHeight: dialogColumn.implicitHeight
            flickableDirection: Flickable.VerticalFlick
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            ScrollBar.vertical: ScrollBar {
                policy: dialogFlick.contentHeight > dialogFlick.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
            }

            ColumnLayout {
                id: dialogColumn
                width: dialogFlick.width
                spacing: 14

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Text {
                        id: titleText
                        visible: dialog.title.length > 0
                        text: dialog.title
                        color: theme.textMain
                        font.pixelSize: theme.hfs(18)
                        font.family: theme.headerFontFamily
                        font.weight: Font.Normal
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }

                    Loader {
                        sourceComponent: dialog.titleButton
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                    }
                }

                ColumnLayout {
                    id: body
                    Layout.fillWidth: true
                    spacing: 12
                }
            }
        }

        ColumnLayout {
            id: footerBox
            visible: children.length > 0
            Layout.fillWidth: true
            spacing: 8
        }
    }
}
