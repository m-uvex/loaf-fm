import QtQuick
import QtQuick.Layouts
import app.loaf

// Office file in a Loaf tab. For viewing; editing is one click away in the
// file's own app.
Item {
    id: root

    property var file: ({})
    property bool active: false
    readonly property bool dirty: false
    readonly property string path: file.path || ""

    function load(f) { file = f; }
    function focusEditor() { view.focusView(); }
    function save() { return true; }
    function reload() { view.load(); }

    Shortcut { enabled: root.active; sequences: [StandardKey.ZoomIn, "Ctrl+="]; onActivated: view.zoomBy(1.25) }
    Shortcut { enabled: root.active; sequence: StandardKey.ZoomOut; onActivated: view.zoomBy(0.8) }
    Shortcut { enabled: root.active; sequence: "Ctrl+0"; onActivated: view.zoomBy(1 / view.zoom) }
    HoverHandler { id: hover }
    Connections {
        target: nativeBridge
        enabled: root.active && hover.hovered
        function onCtrlScroll(delta) {
            var p = root.mapToItem(view, hover.point.position.x, hover.point.position.y);
            view.zoomBy(delta > 0 ? 1.15 : 1 / 1.15, p.x, p.y);
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 12

        FileViewHeader {
            path: root.path
            Layout.fillWidth: true
            title: root.file.name || ""
            subtitle: {
                if (!view.office.ok) return "";
                var s = view.kind === "slides" ? qsTr("Slide %1 of %2").arg(view.current).arg(view.count)
                    : (view.kind === "sheet" ? qsTr("%n sheet(s)", "", view.count) : qsTr("Document"));
                return view.office.truncated ? s + " · " + qsTr("Large file, only the first part is shown") : s;
            }
            ZoomGroup {
                zoom: view.zoom
                onZoomOut: view.zoomBy(0.8)
                onZoomIn: view.zoomBy(1.25)
                onReset: view.zoomBy(1 / view.zoom)
            }
            LoafButton { text: qsTr("Edit in Another App"); icon: "arrow-square-out"; variant: "tonal"; onClicked: core.open_outside(root.path) }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusL
            color: theme.surfaceContainerLow
            clip: true
            OfficeView {
                id: view
                anchors.fill: parent
                anchors.margins: kind === "sheet" ? 8 : 4
                path: root.path
                active: root.active
            }
        }
    }
}
