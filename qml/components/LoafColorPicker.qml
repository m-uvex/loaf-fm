import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// LoafColorPicker -- shared Material 3 Expressive color dialog.
// Preset swatches (theme colors plus a spread of hues), a live preview,
// a hex field with validation, hue/saturation/lightness sliders and
// Done/Cancel. Used for the accent color, icon tint and per-type icon colors.
LoafDialog {
    id: picker
    title: qsTr("Choose color")
    dialogWidth: 440

    // Current color (#rrggbb). Set before open(), or pass through openWith().
    property string color: "#8b5cf6"
    // Offer a "no color" swatch that makes accepted() return "".
    property bool allowEmpty: false

    // Live state while the dialog is open.
    property string selectedColor: "#8b5cf6"
    property bool emptySelected: false
    property bool hexValid: true
    property real hue: 0
    property real saturation: 0.5
    property real lightness: 0.5

    signal accepted(string hex)

    readonly property var hueSwatches: {
        var out = [];
        for (var h = 0; h < 360; h += 30)
            out.push(hslToHex(h, 0.68, 0.54));
        return out;
    }

    readonly property var themeColors: [
        hexOf(theme.primary), hexOf(theme.secondaryContainerFg), hexOf(theme.tertiaryContainer),
        hexOf(theme.danger), hexOf(theme.textMain), hexOf(theme.textMuted)
    ]

    // "" is the optional no-color swatch; its delegate hides unless allowEmpty.
    readonly property var swatches: [""].concat(themeColors).concat(hueSwatches)

    function channel(v) {
        var n = Math.max(0, Math.min(255, Math.round(v * 255)));
        var s = n.toString(16);
        return s.length < 2 ? "0" + s : s;
    }

    function hexOf(c) {
        return "#" + channel(c.r) + channel(c.g) + channel(c.b);
    }

    function validHex(text) {
        return /^#[0-9a-fA-F]{6}$/.test(text);
    }

    function hexToHsl(hex) {
        var r = parseInt(hex.substr(1, 2), 16) / 255;
        var g = parseInt(hex.substr(3, 2), 16) / 255;
        var b = parseInt(hex.substr(5, 2), 16) / 255;
        var max = Math.max(r, g, b);
        var min = Math.min(r, g, b);
        var l = (max + min) / 2;
        var h = 0;
        var s = 0;
        var d = max - min;
        if (d > 0) {
            s = d / (1 - Math.abs(2 * l - 1));
            if (max === r)
                h = ((g - b) / d) % 6;
            else if (max === g)
                h = (b - r) / d + 2;
            else
                h = (r - g) / d + 4;
            h *= 60;
            if (h < 0)
                h += 360;
        }
        return { h: h, s: s, l: l };
    }

    function hslToHex(h, s, l) {
        h = ((h % 360) + 360) % 360;
        s = Math.max(0, Math.min(1, s));
        l = Math.max(0, Math.min(1, l));
        var c = (1 - Math.abs(2 * l - 1)) * s;
        var x = c * (1 - Math.abs((h / 60) % 2 - 1));
        var m = l - c / 2;
        var r = 0;
        var g = 0;
        var b = 0;
        if (h < 60) { r = c; g = x; }
        else if (h < 120) { r = x; g = c; }
        else if (h < 180) { g = c; b = x; }
        else if (h < 240) { g = x; b = c; }
        else if (h < 300) { r = x; b = c; }
        else { r = c; b = x; }
        return "#" + channel(r + m) + channel(g + m) + channel(b + m);
    }

    // Open for a color. With allowDefault set, an empty hex selects the
    // "no color" option and accepted() returns "".
    function openWith(hex, allowDefault) {
        color = hex || "";
        allowEmpty = !!allowDefault;
        open();
    }

    // Push a valid hex color into the live state and the controls.
    function setHex(hex, updateField) {
        var lower = hex.toLowerCase();
        selectedColor = lower;
        var hsl = hexToHsl(lower);
        hue = hsl.h;
        saturation = hsl.s;
        lightness = hsl.l;
        hexValid = true;
        if (updateField && hexField)
            hexField.text = lower;
        syncSliders();
    }

    function syncSliders() {
        if (hueRow)
            hueRow.setValue(hue);
        if (saturationRow)
            saturationRow.setValue(saturation * 100);
        if (lightnessRow)
            lightnessRow.setValue(lightness * 100);
    }

    function applySliders() {
        emptySelected = false;
        hexValid = true;
        selectedColor = hslToHex(hue, saturation, lightness);
        if (hexField)
            hexField.text = selectedColor;
    }

    function pickSwatch(hex) {
        if (hex.length === 0) {
            emptySelected = true;
            hexValid = true;
            if (hexField)
                hexField.text = "";
            return;
        }
        emptySelected = false;
        setHex(hex, true);
    }

    function handleHexInput(raw) {
        var t = raw.trim();
        if (t.length === 0 && allowEmpty) {
            emptySelected = true;
            hexValid = true;
            return;
        }
        if (validHex(t)) {
            emptySelected = false;
            setHex(t, false);
        } else {
            hexValid = false;
        }
    }

    function accept() {
        if (!hexValid)
            return;
        var out = emptySelected ? "" : selectedColor;
        accepted(out);
        close();
    }

    onOpened: {
        var valid = validHex(color);
        emptySelected = allowEmpty && !valid;
        var initial = valid ? color.toLowerCase() : "#8b5cf6";
        setHex(initial, !emptySelected);
        if (emptySelected)
            hexField.text = "";
        hexValid = true;
    }

    // Preview and hex entry.
    RowLayout {
        Layout.fillWidth: true
        spacing: 12

        Rectangle {
            Layout.preferredWidth: 56
            Layout.preferredHeight: 56
            radius: picker.emptySelected ? theme.scaledRadius(12) : 28
            color: picker.emptySelected ? theme.surfaceContainerHighest : picker.selectedColor
            border.width: 1
            border.color: theme.outlineAlpha(theme.outlineVariant)

            Behavior on color { enabled: theme.animate; ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
            Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

            LoafIcon {
                anchors.centerIn: parent
                visible: picker.emptySelected
                name: "prohibit"
                size: 24
                color: theme.textMuted
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            spacing: 4

            LoafTextField {
                id: hexField
                Layout.fillWidth: true
                placeholderText: "#RRGGBB"
                maximumLength: 7
                font.family: theme.monoFontFamily
                Accessible.name: qsTr("Hex color")
                onTextEdited: picker.handleHexInput(text)
                onAccepted: if (picker.hexValid) picker.accept()
            }

            Text {
                text: picker.emptySelected ? qsTr("No color, uses the theme default")
                    : !picker.hexValid ? qsTr("Enter a hex color like #8b5cf6")
                    : qsTr("Hex color")
                color: !picker.hexValid ? theme.danger : theme.textMuted
                font.pixelSize: theme.fs(11)
                font.family: theme.fontFamily
                wrapMode: Text.Wrap
                Layout.fillWidth: true
                Layout.minimumWidth: 0
            }
        }
    }

    Text {
        text: qsTr("Presets")
        color: theme.textMuted
        font.pixelSize: theme.fs(12)
        font.family: theme.fontFamily
    }

    // Preset swatches.
    GridLayout {
        Layout.alignment: Qt.AlignHCenter
        columns: 9
        rowSpacing: 8
        columnSpacing: 8

        Repeater {
            model: picker.swatches

            delegate: Rectangle {
                id: swatch
                required property string modelData
                readonly property bool isEmptySlot: modelData.length === 0
                readonly property bool current: isEmptySlot ? picker.emptySelected
                    : (!picker.emptySelected && picker.selectedColor === modelData.toLowerCase())
                visible: !isEmptySlot || picker.allowEmpty
                Layout.preferredWidth: 32
                Layout.preferredHeight: 32
                radius: current ? theme.scaledRadius(8) : 16
                color: isEmptySlot ? theme.surfaceContainerHighest : modelData
                border.width: current ? 2 : 1
                border.color: current ? theme.textMain : theme.outlineAlpha(theme.outlineVariant)
                scale: swatchMouse.pressed ? 0.9 : (swatchMouse.containsMouse ? 1.1 : 1.0)

                Behavior on radius { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                Behavior on scale { enabled: theme.animate; NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                LoafIcon {
                    anchors.centerIn: parent
                    visible: swatch.isEmptySlot || swatch.current
                    name: swatch.isEmptySlot ? "prohibit" : "check"
                    size: 16
                    color: swatch.isEmptySlot ? theme.textMuted : theme.onColor(swatch.modelData)
                }

                MouseArea {
                    id: swatchMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: picker.pickSwatch(swatch.modelData)
                }

                Accessible.role: Accessible.RadioButton
                Accessible.name: swatch.isEmptySlot ? qsTr("Default color") : swatch.modelData
                Accessible.checked: swatch.current
            }
        }
    }

    // Fine tuning.
    ColumnLayout {
        Layout.fillWidth: true
        spacing: 0

        TuneRow {
            id: hueRow
            label: qsTr("Hue")
            from: 0
            to: 360
            valueText: Math.round(picker.hue) + "\u00b0"
            sliderEnabled: !picker.emptySelected
            onMoved: function(v) { picker.hue = v; picker.applySliders(); }
        }

        TuneRow {
            id: saturationRow
            label: qsTr("Saturation")
            from: 0
            to: 100
            valueText: Math.round(picker.saturation * 100) + "%"
            sliderEnabled: !picker.emptySelected
            onMoved: function(v) { picker.saturation = v / 100; picker.applySliders(); }
        }

        TuneRow {
            id: lightnessRow
            label: qsTr("Lightness")
            from: 0
            to: 100
            valueText: Math.round(picker.lightness * 100) + "%"
            sliderEnabled: !picker.emptySelected
            onMoved: function(v) { picker.lightness = v / 100; picker.applySliders(); }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Item { Layout.fillWidth: true }

        LoafButton {
            text: qsTr("Cancel")
            variant: "text"
            onClicked: picker.close()
        }

        LoafButton {
            text: qsTr("Done")
            variant: "filled"
            enabled: picker.hexValid
            onClicked: picker.accept()
        }
    }

    // One labelled slider line.
    component TuneRow: RowLayout {
        id: tune

        property string label: ""
        property real from: 0
        property real to: 100
        property string valueText: ""
        property bool sliderEnabled: true

        signal moved(real value)

        function setValue(v) {
            slider.value = v;
        }

        Layout.fillWidth: true
        spacing: 10

        Text {
            text: tune.label
            color: theme.textMuted
            font.pixelSize: theme.fs(11)
            font.family: theme.fontFamily
            Layout.preferredWidth: 76
        }

        LoafSlider {
            id: slider
            Layout.fillWidth: true
            Layout.preferredWidth: 180
            Layout.maximumWidth: Number.POSITIVE_INFINITY
            from: tune.from
            to: tune.to
            stepSize: 1
            enabled: tune.sliderEnabled
            showValue: true
            customValueText: tune.valueText
            accessibleName: tune.label
            onMoved: function(v) { tune.moved(v); }
        }
    }
}
