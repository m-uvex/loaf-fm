import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

Item {
    id: card

    property var viewPane: null
    property var hostWindow: null
    property var engineModel: null
    property var fileDragManager: null

    property int itemIndex: 0
    property string itemName: ""
    property string itemPath: ""
    property bool itemIsDir: false
    property bool itemIsSymlink: false
    // Git status letter from the pane: M, A, D, U, or I for ignored.
    property string itemGit: ""
    property string itemIcon: ""
    property string itemSystemIcon: ""
    property string itemCustomIcon: ""
    property string itemTypeIcon: ""
    readonly property string effectiveCustomIcon: itemCustomIcon.length > 0 ? itemCustomIcon : itemTypeIcon
    readonly property var customIcon: effectiveCustomIcon.length > 0 ? JSON.parse(effectiveCustomIcon) : null
    readonly property bool customGlyph: !!customIcon && customIcon.kind === "glyph" && !isCut
    readonly property bool customTheme: !!customIcon && customIcon.kind === "theme" && !isCut
    property bool itemThumbable: false
    property string itemThumbId: ""
    property string itemDisplayName: ""
    property bool itemStarred: false
    property bool isPooled: false

    function clearFolderHover() {
        if (folderDrop.hoveredPath.length > 0) {
            if (card.fileDragManager)
                card.fileDragManager.unhover(folderDrop.hoveredPath, card.engineModel);
            folderDrop.hoveredPath = "";
        }
    }

    GridView.onPooled: {
        card.isPooled = true;
        cardMouse.dragging = false;
        card.clearFolderHover();
        renameDelay.stop();
    }
    GridView.onReused: card.isPooled = false
    ListView.onPooled: {
        card.isPooled = true;
        cardMouse.dragging = false;
        card.clearFolderHover();
        renameDelay.stop();
    }
    ListView.onReused: card.isPooled = false
    onVisibleChanged: {
        if (!visible) {
            cardMouse.dragging = false;
            card.clearFolderHover();
            renameDelay.stop();
        }
    }
    Component.onDestruction: card.clearFolderHover()
    width: viewPane ? viewPane.cellW : 100
    height: viewPane ? viewPane.cellH : 100

    readonly property bool isSelected: !!(viewPane && viewPane.selection && viewPane.selection[itemPath])
    readonly property bool isCut: !!(hostWindow && hostWindow.cutSet && hostWindow.cutSet[itemPath])
    readonly property bool isRenaming: !!(viewPane && viewPane.renamingPath === itemPath)
    readonly property int cols: viewPane ? viewPane.cols() : 1
    readonly property int col: itemIndex % Math.max(1, cols)
    readonly property int rowIdx: Math.floor(itemIndex / Math.max(1, cols))

    readonly property bool isDropTarget: itemIsDir && folderDrop.containsDrag
    readonly property bool hasThumb: theme.showThumbnails && itemThumbable && thumbImg.status === Image.Ready && (thumbImg.implicitWidth > 1 || thumbImg.implicitHeight > 1)
    readonly property bool isCursor: !!(hostWindow && hostWindow.keyboardNavActive && viewPane && viewPane.isActive && viewPane.cursorPath === itemPath)

    Accessible.role: Accessible.ListItem
    Accessible.name: itemName
    Accessible.selected: isSelected

    DropArea {
        id: folderDrop
        property string hoveredPath: ""

        anchors.fill: parent
        enabled: !card.isPooled && card.itemIsDir && card.itemPath.length > 0 && engineModel && !engineModel.read_only
        keys: ["text/uri-list"]
        onEntered: function(drag) {
            hoveredPath = card.itemPath;
            if (fileDragManager)
                fileDragManager.hover(card.itemPath, engineModel, drag);
        }
        onPositionChanged: function(drag) {
            if (hoveredPath !== card.itemPath)
                hoveredPath = card.itemPath;
            if (fileDragManager)
                fileDragManager.hover(card.itemPath, engineModel, drag);
        }
        onExited: card.clearFolderHover()
        onDropped: function(drop) {
            hoveredPath = "";
            if (viewPane)
                viewPane.handleDropOn(drop, card.itemPath, card);
        }
    }

    Rectangle {
        id: hoverOverlay
        anchors.fill: parent
        anchors.margins: 4
        radius: theme.radiusM
        color: card.isDropTarget ? theme.primaryContainer : theme.hoverOverlay
        border.width: card.isDropTarget ? 2 : 0
        border.color: theme.primary
        visible: !card.isSelected && (cardMouse.containsMouse || card.isDropTarget)
    }

    Rectangle {
        anchors.fill: parent
        anchors.margins: 4
        radius: theme.radiusM
        color: "transparent"
        border.width: card.isCursor ? 2 : 0
        border.color: theme.primary
        visible: card.isCursor
    }

    scale: cardMouse.pressed ? 0.94 : ((cardMouse.containsMouse && !card.isSelected) ? 1.03 : 1.0)
    Behavior on scale { enabled: theme.animate; SpringAnimation { spring: theme.springFast; damping: theme.springFastDamping } }

    ColumnLayout {
        id: cardContentCol
        opacity: card.isCut ? 0.52 : ((card.itemName.startsWith(".") || card.itemGit === "I") && !card.isRenaming ? 0.75 : 1.0)
        Behavior on opacity { enabled: theme.animate; NumberAnimation { duration: theme.durationFast } }
        anchors.fill: parent
        anchors.margins: 12 * (viewPane ? viewPane.chromeScale : 1)
        spacing: 6

        Item { Layout.fillHeight: true }

        Item {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: viewPane ? viewPane.iconBox : 48
            Layout.preferredHeight: viewPane ? viewPane.iconBox : 48

            LoafIcon {
                visible: !card.hasThumb && !card.customTheme && (theme.iconSource === "phosphor" || card.customGlyph)
                anchors.centerIn: parent
                name: card.customGlyph ? card.customIcon.name
                    : (card.isCut ? (card.itemIsDir ? "folder-dashed" : "file-dashed") : (card.itemIcon || "file"))
                keepGlyph: card.customGlyph
                weight: card.customGlyph ? (card.customIcon.weight || "") : ""
                size: viewPane ? viewPane.iconSize : 24
                color: card.customGlyph && card.customIcon.color ? card.customIcon.color
                    : card.isSelected ? theme.secondaryContainerFg
                    : (theme.tintIcon(card.itemIsDir) ? theme.iconColorValue : theme.textMain)
            }

            Image {
                visible: !card.hasThumb && !card.customGlyph && (theme.iconSource !== "phosphor" || card.customTheme)
                anchors.centerIn: parent
                source: !hostWindow ? ""
                    : card.customTheme ? hostWindow.systemIcon(card.customIcon.name)
                    : theme.iconSource !== "phosphor" ? hostWindow.systemIcon(card.itemSystemIcon) : ""
                width: (viewPane ? viewPane.iconSize : 24) + 2
                height: (viewPane ? viewPane.iconSize : 24) + 2
                sourceSize.width: 64 * (viewPane ? viewPane.zoom : 1)
                sourceSize.height: 64 * (viewPane ? viewPane.zoom : 1)
                fillMode: Image.PreserveAspectFit
                asynchronous: true
            }

            Item {
                id: thumbFrame
                anchors.centerIn: parent
                visible: card.hasThumb
                readonly property bool square: theme.thumbnailShape !== "original"
                readonly property bool shaped: theme.thumbnailMask(card.itemPath) >= 0
                readonly property real fit: (square || thumbImg.implicitWidth <= 0 || thumbImg.implicitHeight <= 0)
                    ? 0 : Math.min(parent.width / thumbImg.implicitWidth, parent.height / thumbImg.implicitHeight)
                width: fit > 0 ? Math.round(thumbImg.implicitWidth * fit) : parent.width
                height: fit > 0 ? Math.round(thumbImg.implicitHeight * fit) : parent.height

                Image {
                    id: thumbImg
                    anchors.fill: parent
                    source: theme.showThumbnails && card.itemThumbable && card.itemThumbId.length > 0
                        ? ("image://thumb/" + card.itemThumbId + theme.thumbnailSuffix(card.itemPath, thumbFrame.square)) : ""
                    fillMode: thumbFrame.square ? Image.PreserveAspectCrop : Image.Stretch
                    sourceSize.width: viewPane ? viewPane.thumbBox : 64
                    sourceSize.height: viewPane ? viewPane.thumbBox : 64
                    asynchronous: true
                    cache: false
                    smooth: true
                    mipmap: true
                }

                Rectangle {
                    visible: !thumbFrame.shaped
                    anchors.fill: parent
                    radius: theme.scaledRadius(Math.min(width, height) / 6)
                    color: "transparent"
                    border.color: card.isSelected ? theme.secondaryContainer : theme.outlineAlpha(theme.outlineVariant)
                    border.width: 1
                    opacity: card.isSelected ? 0.75 : 0.35
                }
            }
            Rectangle {
                visible: card.itemGit.length > 0 && card.itemGit !== "I"
                width: 12; height: 12; radius: 6
                // New items get a ring, changed ones a filled dot.
                color: card.itemGit === "U" || card.itemGit === "D" ? theme.danger
                    : card.itemGit === "A" ? theme.surfaceContainer : theme.primary
                border.color: card.itemGit === "A" ? theme.primary : theme.surfaceContainer
                border.width: 2
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.margins: -2
            }
            Rectangle {
                visible: card.itemIsSymlink
                width: 14; height: 14; radius: theme.scaledRadius(7)
                color: theme.surfaceContainer
                border.color: theme.outlineAlpha(theme.outlineVariant)
                border.width: 1
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                LoafIcon { anchors.centerIn: parent; name: "arrow-square-out"; size: 9; color: theme.primary }
            }
            LoafIcon {
                visible: card.itemStarred
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.margins: -4
                name: "star"
                size: 13
                color: theme.primary
            }
        }

        Loader {
            Layout.fillWidth: true
            Layout.preferredHeight: 30
            active: true
            sourceComponent: card.isRenaming ? renameEditor : nameLabel

            Component {
                id: nameLabel
                Text {
                    id: gridNameLabel
                    readonly property string shownName: theme.displayName((engineModel && engineModel.is_searching_everywhere) ? (card.itemDisplayName || card.itemName) : card.itemName, card.itemIsDir)
                    readonly property string elidedName: nativeBridge.elideFileName(shownName, font, width, 2, card.itemIsDir || !theme.showExtensions)
                    // Qt does not break at "_" or ".", so zero-width spaces give it somewhere to.
                    text: elidedName !== shownName ? elidedName : shownName.replace(/([_.])(?=.)/g, "$1\u200b")
                    textFormat: Text.PlainText
                    color: card.isSelected ? theme.secondaryContainerFg : theme.textMain
                    font.pixelSize: theme.fs(11)
                    font.bold: card.itemIsDir || card.isSelected
                    font.weight: theme.fw(card.itemIsDir || card.isSelected)
                    font.family: theme.fontFamily
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignTop
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight

                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.NoButton
                        hoverEnabled: true
                        onEntered: if ((gridNameLabel.truncated || gridNameLabel.elidedName !== gridNameLabel.shownName) && typeof tooltip !== "undefined") tooltip.show(gridNameLabel, gridNameLabel.shownName)
                        onExited: if (typeof tooltip !== "undefined") tooltip.hide(gridNameLabel)
                    }
                }
            }
            Component {
                id: renameEditor
                InlineRename {
                    originalName: card.itemName
                    isDir: card.itemIsDir
                    onCommit: function(text) { if (viewPane) viewPane.commitRename(card.itemPath, text); }
                    onCancel: if (viewPane) viewPane.cancelRename()
                }
            }
        }

        Item { Layout.fillHeight: true }
    }

    MouseArea {
        id: cardMouse
        anchors.fill: parent
        anchors.margins: 4
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
        preventStealing: true
        onWheel: function(wheel) { wheel.accepted = false; }

        property point pressPt
        property bool dragging: false

        onPressed: function(mouse) {
            if (viewPane) viewPane.activated();
            if (hostWindow) hostWindow.defocusInputs();
            pressPt = Qt.point(mouse.x, mouse.y);
            dragging = false;
            if (mouse.button === Qt.LeftButton && !card.isSelected
                    && !(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier))) {
                if (viewPane) viewPane.selectRow(card.itemIndex, false, false);
            }
        }
        onPositionChanged: function(mouse) {
            if (dragging || !(mouse.buttons & (Qt.LeftButton | Qt.RightButton)) || (viewPane && viewPane.renamingPath === card.itemPath))
                return;
            if (engineModel && (engineModel.location_kind === "archive" || engineModel.location_kind === "trash" || (engineModel.location_kind === "mtp" && engineModel.read_only)))
                return;
            var dx = mouse.x - pressPt.x, dy = mouse.y - pressPt.y;
            if (dx * dx + dy * dy >= 36) {
                dragging = true;
                if (!card.isSelected && viewPane)
                    viewPane.selectRow(card.itemIndex, false, false);
                if (fileDragManager) {
                    fileDragManager.isRmb = !!(mouse.buttons & Qt.RightButton);
                    fileDragManager.cursorPos = hostWindow ? mapToItem(hostWindow.contentItem, mouse.x, mouse.y) : Qt.point(mouse.x, mouse.y);
                    fileDragManager.begin(viewPane ? viewPane.selectedPaths() : [], mouse);
                }
            }
        }
        onReleased: if (dragging) { if (fileDragManager) fileDragManager.cancelPending(); dragging = false; }
        onCanceled: if (dragging) { if (fileDragManager) fileDragManager.cancelPending(); dragging = false; }
        onClicked: function(mouse) {
            if (mouse.button === Qt.MiddleButton) {
                if (hostWindow) hostWindow.newTab(card.itemPath);
                return;
            }
            if (mouse.button === Qt.RightButton) {
                if (!card.isSelected && viewPane)
                    viewPane.selectRow(card.itemIndex, false, false);
                if (hostWindow) {
                    var pt = mapToItem(hostWindow.contentItem, mouse.x, mouse.y);
                    hostWindow.openItemMenu(viewPane, card.itemIndex, pt.x, pt.y);
                }
            } else {
                if (hostWindow && hostWindow.closeContextMenu) hostWindow.closeContextMenu();
                if (!(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier)) && theme.clickToOpen === "single") {
                    if (viewPane) viewPane.openRow(card.itemIndex);
                    return;
                }
                var wasOnlySelected = card.isSelected && viewPane && viewPane.selectedCount === 1;
                if (viewPane)
                    viewPane.selectRow(card.itemIndex, !!(mouse.modifiers & Qt.ControlModifier), !!(mouse.modifiers & Qt.ShiftModifier));
                if (wasOnlySelected && !(mouse.modifiers & (Qt.ControlModifier | Qt.ShiftModifier))
                        && theme.clickToRename && mouse.y > card.height * 0.6)
                    renameDelay.restart();
            }
        }
        onDoubleClicked: function(mouse) {
            renameDelay.stop();
            if (mouse.button === Qt.LeftButton && viewPane)
                viewPane.openRow(card.itemIndex);
        }
        Timer { id: renameDelay; interval: 500; onTriggered: if (viewPane) viewPane.startRename() }
    }
}
