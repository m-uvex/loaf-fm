import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Icon picker for a file or folder. The left column previews the choice
// with its options (Phosphor weight and style, color); the right side lists
// every icon of the active icon set. Phosphor glyphs and system theme icons
// are both stored as a spec handed to core.set_custom_icon_spec().
LoafDialog {
    id: picker
    dialogWidth: Math.min(window.width - 64, 860)

    property string path: ""
    property string fallbackIcon: "file"
    property string fallbackSystemIcon: ""
    property bool typeMode: false
    property string typeKey: ""
    property bool allowThumbnail: false
    property bool thumbnailSelected: false
    property bool pcMode: false
    signal changed()

    readonly property bool usesGlyphs: theme.glyphIcons
    property string selected: ""
    property string colorValue: ""
    property int weightIndex: 2
    property string style: "outline"
    property string filter: ""
    property var allNames: []

    readonly property var weights: ["thin", "light", "regular", "bold"]
    readonly property string weight: style === "fill" ? "fill"
        : style === "duotone" ? "duotone" : weights[weightIndex]
    readonly property var names: {
        var f = filter.trim().toLowerCase();
        if (f.length === 0)
            return allNames;
        return allNames.filter(function (n) { return n.indexOf(f) >= 0; });
    }
    function loadNames() {
        if (usesGlyphs) {
            theme.allIconWeights = true;
            allNames = Object.keys(theme.glyphs).sort();
        } else {
            allNames = JSON.parse(core.theme_icon_names_json(theme.iconSource === "custom" ? theme.customIconTheme : theme.iconSource) || "[]");
        }
    }

    function applySpec(spec) {
        selected = spec ? (spec.name || "") : "";
        colorValue = spec && spec.color ? spec.color : "";
        var w = spec && spec.weight ? spec.weight : "regular";
        style = w === "fill" || w === "duotone" ? w : "outline";
        weightIndex = Math.max(0, weights.indexOf(w === "fill" || w === "duotone" ? "regular" : w));
    }

    // The icon of this computer, kept under its own setting.
    function showForPc(spec) {
        pcMode = true;
        typeMode = false;
        typeKey = "";
        allowThumbnail = false;
        thumbnailSelected = false;
        path = "";
        fallbackIcon = core.device_type === "laptop" ? "laptop" : "desktop";
        fallbackSystemIcon = "computer";
        filter = "";
        applySpec(spec);
        loadNames();
        open();
        search.forceActiveFocus();
    }

    function showFor(itemPath, info) {
        pcMode = false;
        typeMode = false;
        typeKey = "";
        allowThumbnail = false;
        thumbnailSelected = false;
        path = itemPath;
        fallbackIcon = info.icon || (info.is_dir ? "folder" : "file");
        fallbackSystemIcon = info.system_icon || "";
        filter = "";
        var spec = info.custom_icon_spec ? JSON.parse(info.custom_icon_spec) : null;
        applySpec(spec);
        loadNames();
        open();
        search.forceActiveFocus();
    }

    function showForType(key, label, info, canThumb) {
        pcMode = false;
        typeMode = true;
        typeKey = key;
        allowThumbnail = !!canThumb;
        path = "";
        fallbackIcon = info.icon || "file";
        fallbackSystemIcon = info.system_icon || "";
        filter = "";
        var raw = info.type_value || "";
        thumbnailSelected = (raw === "thumbnail");
        var spec = (raw.length > 0 && raw !== "thumbnail") ? JSON.parse(raw) : null;
        applySpec(spec);
        loadNames();
        open();
        search.forceActiveFocus();
    }

    function apply() {
        var err = "";
        if (pcMode) {
            err = core.set_pc_custom_icon(selected.length === 0 ? "" : JSON.stringify({
                kind: usesGlyphs ? "glyph" : "theme",
                name: selected,
                color: usesGlyphs ? colorValue : "",
                weight: usesGlyphs ? weight : ""
            }));
        } else if (typeMode) {
            if (thumbnailSelected) {
                err = core.set_file_type_icon(typeKey, "thumbnail");
            } else if (selected.length === 0) {
                core.clear_file_type_icon(typeKey);
            } else {
                err = core.set_file_type_icon(typeKey, JSON.stringify({
                    kind: usesGlyphs ? "glyph" : "theme",
                    name: selected,
                    color: usesGlyphs ? colorValue : "",
                    weight: usesGlyphs ? weight : ""
                }));
            }
        } else {
            if (selected.length === 0) {
                core.clear_custom_icon(path);
            } else {
                err = core.set_custom_icon_spec(path, JSON.stringify({
                    kind: usesGlyphs ? "glyph" : "theme",
                    name: selected,
                    color: usesGlyphs ? colorValue : "",
                    weight: usesGlyphs ? weight : ""
                }));
            }
        }
        if (err.length > 0) {
            window.toast("error", err);
            return;
        }
        window.refreshPanes();
        changed();
        close();
    }

    RowLayout {
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(window.height * 0.7, 560)
        spacing: 16

        // Preview and options.
        ColumnLayout {
            Layout.preferredWidth: 240
            Layout.maximumWidth: 240
            Layout.fillHeight: true
            spacing: 14

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 200
                radius: theme.radiusXl
                color: theme.surfaceContainer
                border.width: 1
                border.color: theme.outlineAlpha(theme.borderSubtle)

                MaterialShape {
                    anchors.centerIn: parent
                    width: 136
                    height: 136
                    shape: previewMouse.containsMouse ? MaterialShape.Sunny : MaterialShape.Cookie12Sided
                    color: theme.surfaceContainerHighest
                    animationDuration: theme.animate ? 450 : 0
                }
                LoafIcon {
                    visible: !picker.thumbnailSelected && picker.usesGlyphs
                    anchors.centerIn: parent
                    name: picker.selected || picker.fallbackIcon
                    weight: picker.selected ? picker.weight : ""
                    keepGlyph: picker.usesGlyphs
                    size: 72
                    color: picker.colorValue || theme.textMain
                }
                Image {
                    visible: !picker.thumbnailSelected && !picker.usesGlyphs
                    anchors.centerIn: parent
                    width: 80
                    height: 80
                    source: window.systemIcon(picker.selected || picker.fallbackSystemIcon)
                    sourceSize.width: 160
                    sourceSize.height: 160
                    fillMode: Image.PreserveAspectFit
                }
                Column {
                    visible: picker.thumbnailSelected
                    anchors.centerIn: parent
                    spacing: 8
                    LoafIcon {
                        anchors.horizontalCenter: parent.horizontalCenter
                        name: "image"
                        size: 56
                        color: theme.primary
                    }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: qsTr("Thumbnail")
                        color: theme.textMuted
                        font.pixelSize: theme.fs(12)
                    }
                }
                MouseArea { id: previewMouse; anchors.fill: parent; hoverEnabled: true }
            }

            LoafButton {
                visible: picker.allowThumbnail
                Layout.fillWidth: true
                text: qsTr("Use thumbnail")
                icon: "image"
                variant: picker.thumbnailSelected ? "filled" : "tonal"
                onClicked: { picker.thumbnailSelected = true; picker.selected = ""; }
            }

            ColumnLayout {
                visible: picker.usesGlyphs
                Layout.fillWidth: true
                spacing: 10

                LoafSegmented {
                    Layout.fillWidth: true
                    options: [
                        { value: "outline", label: qsTr("Outline"), icon: "circle" },
                        { value: "fill", label: qsTr("Fill"), icon: "circle-half" },
                        { value: "duotone", label: qsTr("Duo"), icon: "circle-dashed" }
                    ]
                    value: picker.style
                    onSelected: function(v) { picker.style = v; }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 10
                    opacity: picker.style === "outline" ? 1 : 0.4
                    enabled: picker.style === "outline"
                    LoafIcon { name: "line-segment"; size: 16; keepGlyph: true; weight: "thin"; color: theme.textMuted }
                    LoafSlider {
                        Layout.fillWidth: true
                        from: 0
                        to: 3
                        stepSize: 1
                        value: picker.weightIndex
                        showValue: false
                        accessibleName: qsTr("Weight")
                        onMoved: function(v) { picker.weightIndex = Math.round(v); }
                    }
                    LoafIcon { name: "line-segment"; size: 16; keepGlyph: true; weight: "bold"; color: theme.textMuted }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Rectangle {
                        Layout.preferredWidth: 30
                        Layout.preferredHeight: 30
                        radius: picker.colorValue.length > 0 ? theme.scaledRadius(8) : 15
                        color: picker.colorValue.length > 0 ? picker.colorValue : theme.surfaceContainerHighest
                        border.width: 1
                        border.color: theme.outlineAlpha(theme.outlineVariant)

                        LoafIcon {
                            anchors.centerIn: parent
                            visible: picker.colorValue.length === 0
                            name: "drop"
                            size: 14
                            color: theme.textMuted
                        }
                    }

                    LoafButton {
                        Layout.fillWidth: true
                        text: qsTr("Color")
                        icon: "eyedropper"
                        variant: "tonal"
                        onClicked: colorPicker.openWith(picker.colorValue, true)
                    }
                }
            }

            Item { Layout.fillHeight: true }

            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                LoafButton {
                    text: qsTr("Reset")
                    icon: "arrow-counter-clockwise"
                    variant: "text"
                    onClicked: {
                        picker.selected = "";
                        picker.thumbnailSelected = picker.typeMode && picker.allowThumbnail;
                        picker.apply();
                    }
                }
                Item { Layout.fillWidth: true }
                LoafButton {
                    text: qsTr("Cancel")
                    variant: "text"
                    onClicked: picker.close()
                }
                LoafButton {
                    text: qsTr("Apply")
                    variant: "filled"
                    enabled: picker.typeMode || picker.thumbnailSelected || picker.selected.length > 0
                    onClicked: picker.apply()
                }
            }
        }

        // Icon grid.
        Rectangle {
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: theme.radiusXl
            color: theme.surfaceContainer
            border.width: 1
            border.color: theme.outlineAlpha(theme.borderSubtle)

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 10

                LoafTextField {
                    id: search
                    Layout.fillWidth: true
                    placeholderText: qsTr("Search %n icon(s)", "", picker.allNames.length)
                    text: picker.filter
                    // Filter after a short pause so fast typing rebuilds the grid once.
                    onTextChanged: filterTimer.restart()
                }

                Timer {
                    id: filterTimer
                    interval: 150
                    onTriggered: picker.filter = search.text
                }

                GridView {
                    id: grid
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    cellWidth: Math.floor(width / Math.max(1, Math.floor(width / 60)))
                    cellHeight: 60
                    model: picker.names
                    reuseItems: true
                    cacheBuffer: cellHeight * 2
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {}

                    delegate: Item {
                        id: cell
                        required property string modelData
                        readonly property bool current: picker.selected === modelData
                        width: grid.cellWidth
                        height: grid.cellHeight

                        Rectangle {
                            anchors.centerIn: parent
                            width: 52
                            height: 52
                            radius: cell.current ? theme.scaledRadius(16) : 26
                            color: cell.current ? theme.primaryContainer
                                : (cellMouse.containsMouse ? theme.hoverOverlay : "transparent")
                            Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                        }
                        LoafIcon {
                            visible: picker.usesGlyphs
                            anchors.centerIn: parent
                            name: cell.modelData
                            keepGlyph: true
                            size: 26
                            color: cell.current ? theme.primaryContainerFg : theme.textMain
                        }
                        Image {
                            visible: !picker.usesGlyphs
                            anchors.centerIn: parent
                            width: 32
                            height: 32
                            source: picker.usesGlyphs ? "" : window.systemIcon(cell.modelData)
                            sourceSize.width: 64
                            sourceSize.height: 64
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                        }
                        MouseArea {
                            id: cellMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: if (typeof tooltip !== "undefined") tooltip.show(cellMouse, cell.modelData)
                            onExited: if (typeof tooltip !== "undefined") tooltip.hide(cellMouse)
                            onClicked: { picker.thumbnailSelected = false; picker.selected = cell.modelData; }
                            onDoubleClicked: { picker.thumbnailSelected = false; picker.selected = cell.modelData; picker.apply(); }
                        }
                    }
                }
            }
        }
    }

    // Per-icon color picker. "" means no tint (theme default).
    LoafColorPicker {
        id: colorPicker
        onAccepted: function(hex) { picker.colorValue = hex; }
    }
}
