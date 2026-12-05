import QtQuick
import QtQuick.Layouts
import Loaf.Core
import Loaf.Theme
import Loaf.Shaders

// UsageBar -- storage usage bar (value clamped to 0..1). By default the used
// part is drawn via the GLSL wavy_usage_bar shader with a low-power fallback.
Item {
    id: root

    property real value: 0
    property color barColor: theme.primary
    property color trackColor: theme.track
    property bool wavy: true
    property real thickness: 4
    property real amplitude: 3
    property real wavelength: 40
    property real phase: 0

    Layout.fillWidth: true
    Layout.preferredHeight: implicitHeight
    implicitHeight: root.wavy ? root.thickness + root.amplitude * 2 + 2 : 6
    implicitWidth: 120

    readonly property real clampedValue: Math.max(0, Math.min(1, isNaN(root.value) ? 0 : root.value))
    property real shown: root.clampedValue
    Behavior on shown {
        enabled: theme.animate
        NumberAnimation {
            duration: 420
            easing.type: Easing.OutCubic
        }
    }

    NumberAnimation on phase {
        running: root.visible && theme.animate && root.wavy
        from: 0
        to: 2 * Math.PI
        duration: 2400
        loops: Animation.Infinite
        easing.type: Easing.Linear
    }

    Connections {
        target: theme
        function onAnimateChanged() {
            if (!theme.animate)
                root.phase = 0;
        }
    }

    Loader {
        anchors.fill: parent
        sourceComponent: root.wavy ? wavyBarComp : flatBarComp
    }

    Component {
        id: flatBarComp
        Item {
            Rectangle {
                anchors.fill: parent
                radius: theme.pillRadius(width, height)
                color: root.trackColor
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationNormal
                    }
                }
            }
            Rectangle {
                height: parent.height
                radius: theme.pillRadius(width, height)
                color: root.barColor
                width: parent.width * root.shown
                Behavior on color {
                    enabled: theme.animate
                    ColorAnimation {
                        duration: theme.durationNormal
                    }
                }
            }
        }
    }

    Component {
        id: wavyBarComp
        WavyUsageBar {
            value: root.shown
            barColor: root.barColor
            trackColor: root.trackColor
            thickness: root.thickness
            amplitude: root.amplitude
            wavelength: root.wavelength
            phase: root.phase
            lowPower: theme.lowPower || GraphicsInfo.api === GraphicsInfo.Software
        }
    }
}
