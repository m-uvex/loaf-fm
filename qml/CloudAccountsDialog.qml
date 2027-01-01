import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import M3Shapes
import app.loaf

// Adding a cloud account. Services with browser sign-in open the provider's
// page; when that doesn't work out (rclone's shared app gets rate limited),
// rclone's own setup can run in a terminal, or the account can use the
// person's own app credentials or a token. GNOME accounts are added in GNOME
// Settings, which only it can do, and show up here when done. Accounts are
// managed in Settings → Network.
LoafDialog {
    id: dialog

    // "add", "form", "signin", "saving", "key", "terminal" or "gnome".
    property string mode: "add"
    property bool rcloneInstalled: true
    property bool gnomeAvailable: true
    property var providers: []
    property var provider: null
    property string signInUrl: ""
    property string error: ""
    // What a terminal setup is expected to save.
    property string waitingFor: ""
    // Accounts there before GNOME Settings opened.
    property var idsBefore: []

    signal added(string name)

    title: mode === "add" ? qsTr("Add a Cloud Account")
        : mode === "gnome" ? qsTr("GNOME Account")
        : provider ? provider.name : ""
    dialogWidth: 520
    closePolicy: busy ? Popup.NoAutoClose : (Popup.CloseOnEscape | Popup.CloseOnPressOutside)

    readonly property bool busy: mode === "signin" || mode === "saving"
    readonly property var keyLabels: provider && provider.keyLabels && provider.keyLabels[0]
        ? provider.keyLabels : [qsTr("Client ID"), qsTr("Client secret")]

    function openFor() {
        try { providers = JSON.parse(core.cloud_providers_json()); } catch (e) { providers = []; }
        error = "";
        provider = null;
        mode = "add";
        open();
        core.cloud_accounts();
    }

    function pick(p) {
        error = "";
        provider = p;
        if (p.oauth) {
            signIn({});
        } else {
            mode = "form";
            formRepeater.model = p.fields;
            nameField.text = "";
            Qt.callLater(function() {
                var first = formRepeater.itemAt(0);
                if (first) first.forceActiveFocus();
            });
        }
    }

    function signIn(values) {
        error = "";
        signInUrl = "";
        mode = values.token ? "saving" : "signin";
        core.cloud_add(provider.id, JSON.stringify(values));
    }

    function submitForm() {
        var values = { name: nameField.text };
        for (var i = 0; i < formRepeater.count; i++) {
            var row = formRepeater.itemAt(i);
            values[row.key] = row.text;
        }
        error = "";
        mode = "saving";
        core.cloud_add(provider.id, JSON.stringify(values));
    }

    function useOwnKey() {
        if (mode === "signin") core.cloud_cancel_add();
        error = "";
        idField.text = "";
        secretField.text = "";
        tokenField.text = "";
        mode = "key";
        idField.forceActiveFocus();
    }

    function submitKey() {
        var id = idField.text.trim(), secret = secretField.text.trim(), token = tokenField.text.trim();
        if (token.length === 0 && (id.length === 0 || secret.length === 0)) {
            error = qsTr("Fill in both the %1 and the %2, or paste a token.").arg(keyLabels[0]).arg(keyLabels[1]);
            return;
        }
        signIn({ client_id: id, client_secret: secret, token: token });
    }

    function useTerminal() {
        if (mode === "signin") core.cloud_cancel_add();
        var reply;
        try { reply = JSON.parse(core.cloud_add_in_terminal(provider.id)); } catch (e) { reply = { error: qsTr("Couldn't open a terminal") }; }
        if (reply.error) {
            error = reply.error;
            mode = "key";
            return;
        }
        error = "";
        waitingFor = reply.name;
        mode = "terminal";
        watch.start();
    }

    function addGnome() {
        error = "";
        mode = "gnome";
        core.cloud_open_gnome_settings();
        watch.start();
    }

    function back() {
        watch.stop();
        error = "";
        mode = "add";
    }

    function finish(name) {
        watch.stop();
        dialog.added(name);
        dialog.close();
    }

    onClosed: {
        watch.stop();
        if (mode === "signin") core.cloud_cancel_add();
    }

    // Nothing says when a terminal setup or GNOME Settings is done; look
    // every few seconds.
    Timer { id: watch; interval: 2500; repeat: true; onTriggered: core.cloud_accounts() }

    Connections {
        target: core
        function onCloud_accounts_ready(json) {
            var data;
            try { data = JSON.parse(json); } catch (e) { return; }
            var accounts = data.accounts || [];
            dialog.rcloneInstalled = !!data.rclone;
            dialog.gnomeAvailable = !!data.gnome;
            if (dialog.mode === "terminal") {
                var saved = accounts.filter(function(a) { return a.source === "rclone" && a.id === dialog.waitingFor; });
                if (saved.length > 0) dialog.finish(saved[0].name);
            } else if (dialog.mode === "gnome") {
                var fresh = accounts.filter(function(a) {
                    return a.source === "gnome" && dialog.idsBefore.indexOf(a.id) < 0;
                });
                if (fresh.length > 0) dialog.finish(fresh[0].name);
            } else {
                dialog.idsBefore = accounts.map(function(a) { return a.id; });
            }
        }
        function onCloud_sign_in_url(url) {
            if (dialog.mode !== "signin") return;
            dialog.signInUrl = url;
            core.open_uri(url);
        }
        function onCloud_add_done(name, err) {
            if (dialog.mode !== "signin" && dialog.mode !== "saving") return;
            if (err.length > 0) {
                dialog.error = err;
                dialog.mode = !dialog.provider ? "add" : !dialog.provider.oauth ? "form" : "key";
                return;
            }
            dialog.finish(name);
        }
    }

    // Status line on top, as in the other dialogs.
    RowLayout {
        Layout.fillWidth: true
        spacing: 12
        visible: status.text.length > 0

        LoafShapeLoader {
            visible: dialog.busy || dialog.mode === "gnome" || dialog.mode === "terminal"
            running: visible
            size: 34
        }

        Text {
            id: status
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: dialog.error.length > 0 ? theme.danger : theme.textMuted
            font.pixelSize: theme.fs(13)
            text: dialog.error.length > 0 ? dialog.error
                : dialog.mode === "add" ? qsTr("Pick a service. Most sign in through your browser, so Loaf never sees your password.")
                : dialog.mode === "signin"
                    ? qsTr("Finish signing in to %1 in your browser. This picks up as soon as you allow access.").arg(dialog.provider ? dialog.provider.name : "")
                : dialog.mode === "saving" ? qsTr("Connecting to %1…").arg(dialog.provider ? dialog.provider.name : "")
                : dialog.mode === "key"
                    ? qsTr("Sign in with your own %1 app, which rclone's shared one can't rate limit, or paste a token from rclone authorize.").arg(dialog.provider ? dialog.provider.name : "")
                : dialog.mode === "terminal"
                    ? qsTr("Finish setting up %1 in the terminal. It shows up here as soon as rclone saves it.").arg(dialog.waitingFor)
                : dialog.mode === "gnome" ? qsTr("Add the account in GNOME Settings. It shows up here as soon as it's added.")
                : dialog.mode === "form" && dialog.provider && dialog.provider.id === "nextcloud"
                    ? qsTr("Use an app password from Nextcloud's Security settings, not your main one.")
                : ""
        }
    }

    // One group of service tiles, or why it can't be used.
    component Section: ColumnLayout {
        id: section
        property string heading: ""
        property bool available: true
        property string missing: ""
        property var items: []
        Layout.fillWidth: true
        spacing: 8

        Text {
            text: section.heading
            color: theme.textMuted
            font.pixelSize: theme.fs(12)
            font.weight: Font.DemiBold
        }
        Rectangle {
            visible: !section.available
            Layout.fillWidth: true
            implicitHeight: missingRow.implicitHeight + 24
            radius: theme.radiusL
            color: theme.surfaceContainer
            RowLayout {
                id: missingRow
                anchors.fill: parent
                anchors.margins: 12
                spacing: 12
                LoafIcon { name: "info"; size: 20; color: theme.textMuted }
                Text {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    text: section.missing
                    color: theme.textMain
                    font.pixelSize: theme.fs(13)
                }
            }
        }
        Flow {
            id: tiles
            visible: section.available
            Layout.fillWidth: true
            Layout.preferredWidth: dialog.dialogWidth - 48
            spacing: 8
            Repeater {
                model: section.available ? section.items : []
                delegate: Rectangle {
                    id: tile
                    required property var modelData
                    width: Math.floor((tiles.width - 16) / 3)
                    height: 96
                    radius: theme.radiusL
                    color: tileMouse.containsMouse ? theme.surfaceContainerHigh : theme.surfaceContainer
                    scale: tileMouse.pressed ? 0.96 : 1
                    Behavior on color { ColorAnimation { duration: theme.motionEffects; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveEffects } }
                    Behavior on scale { NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }

                    MaterialShape {
                        id: tileShape
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 14
                        width: 40; height: 40
                        shape: tileMouse.containsMouse ? MaterialShape.Cookie12Sided : MaterialShape.Cookie9Sided
                        color: tile.modelData.gnome ? theme.secondaryContainer : theme.primaryContainer
                        rotation: tileMouse.containsMouse ? 30 : 0
                        Behavior on rotation { NumberAnimation { duration: theme.motionFast; easing.type: Easing.BezierSpline; easing.bezierCurve: theme.curveSpatialFast } }
                    }
                    LoafIcon {
                        anchors.centerIn: tileShape
                        name: tile.modelData.icon
                        size: 20
                        color: tile.modelData.gnome ? theme.secondaryContainerFg : theme.primaryContainerFg
                    }
                    Text {
                        x: 6
                        width: tile.width - 12
                        y: 62
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        text: tile.modelData.name
                        color: theme.textMain
                        font.pixelSize: theme.fs(12)
                    }
                    MouseArea {
                        id: tileMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: tile.modelData.gnome ? dialog.addGnome() : dialog.pick(tile.modelData)
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: tile.modelData.name
                }
            }
        }
    }

    Section {
        visible: dialog.mode === "add"
        heading: qsTr("Through rclone")
        available: dialog.rcloneInstalled
        missing: qsTr("rclone isn't installed, so these services can't be added yet. Install rclone from your package manager, then open this again.")
        items: dialog.providers
    }

    Section {
        visible: dialog.mode === "add"
        heading: qsTr("Through GNOME")
        available: dialog.gnomeAvailable
        missing: qsTr("GNOME Settings isn't installed, so GNOME accounts can't be added here. Accounts added elsewhere still show up in Settings → Network.")
        items: [{ id: "gnome", name: qsTr("GNOME Account"), icon: "user-circle", gnome: true }]
    }

    // Fields for services without browser sign-in.
    ColumnLayout {
        visible: dialog.mode === "form"
        Layout.fillWidth: true
        spacing: 8

        Repeater {
            id: formRepeater
            delegate: LoafTextField {
                required property var modelData
                readonly property string key: modelData.key
                Layout.fillWidth: true
                placeholderText: modelData.required ? modelData.label : qsTr("%1 (optional)").arg(modelData.label)
                echoMode: modelData.password ? TextInput.Password : TextInput.Normal
                onAccepted: dialog.submitForm()
            }
        }
        LoafTextField {
            id: nameField
            Layout.fillWidth: true
            placeholderText: qsTr("Name in Loaf (optional)")
            onAccepted: dialog.submitForm()
        }
    }

    // The service's own app credentials, or a token.
    ColumnLayout {
        visible: dialog.mode === "key"
        Layout.fillWidth: true
        spacing: 8

        LoafTextField {
            id: idField
            Layout.fillWidth: true
            placeholderText: dialog.keyLabels[0]
            onAccepted: secretField.forceActiveFocus()
        }
        LoafTextField {
            id: secretField
            Layout.fillWidth: true
            placeholderText: dialog.keyLabels[1]
            echoMode: TextInput.Password
            onAccepted: dialog.submitKey()
        }
        LoafTextField {
            id: tokenField
            Layout.fillWidth: true
            placeholderText: qsTr("Or paste a token (optional)")
            echoMode: TextInput.Password
            onAccepted: dialog.submitKey()
        }
    }

    // The three ways to sign in, while the browser one runs or after a
    // problem: open the page again, rclone's setup in a terminal, or the
    // service's own app credentials.
    Flow {
        visible: dialog.mode === "signin" || dialog.mode === "key"
        Layout.fillWidth: true
        spacing: 4
        LoafButton {
            visible: dialog.signInUrl.length > 0 && dialog.mode === "signin"
            text: qsTr("Open the Page Again")
            icon: "arrow-square-out"
            variant: "text"
            onClicked: core.open_uri(dialog.signInUrl)
        }
        LoafButton {
            text: qsTr("Use the Terminal")
            icon: "terminal-window"
            variant: "text"
            onClicked: dialog.useTerminal()
        }
        LoafButton {
            visible: dialog.mode === "signin"
            text: qsTr("Use Your Own %1").arg(dialog.keyLabels[0].replace(/\b\w/g, function(c) { return c.toUpperCase(); }))
            icon: "key"
            variant: "text"
            onClicked: dialog.useOwnKey()
        }
        LoafButton {
            visible: dialog.mode === "key" && !!(dialog.provider && dialog.provider.help)
            text: qsTr("How to Make One")
            icon: "arrow-square-out"
            variant: "text"
            onClicked: core.open_uri(dialog.provider.help)
        }
    }

    RowLayout {
        Layout.fillWidth: true
        LoafButton {
            visible: dialog.mode === "gnome"
            text: qsTr("Open GNOME Settings Again")
            icon: "arrow-square-out"
            variant: "text"
            onClicked: core.cloud_open_gnome_settings()
        }
        Item { Layout.fillWidth: true }
        LoafButton {
            visible: dialog.mode === "form" || dialog.mode === "gnome" || dialog.mode === "terminal" || dialog.mode === "key"
            text: qsTr("Back")
            onClicked: dialog.back()
        }
        LoafButton {
            visible: dialog.mode === "add"
            text: qsTr("Close")
            onClicked: dialog.close()
        }
        LoafButton {
            visible: dialog.busy
            text: qsTr("Cancel")
            enabled: dialog.mode === "signin"
            onClicked: { core.cloud_cancel_add(); dialog.mode = "add"; }
        }
        LoafButton {
            visible: dialog.mode === "form"
            text: qsTr("Add")
            variant: "filled"
            onClicked: dialog.submitForm()
        }
        LoafButton {
            visible: dialog.mode === "key"
            text: tokenField.text.trim().length > 0 ? qsTr("Add") : qsTr("Sign In")
            variant: "filled"
            onClicked: dialog.submitKey()
        }
    }
}
