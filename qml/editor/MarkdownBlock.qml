import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import M3Shapes
import LoafEditor
import app.loaf

// One Markdown block as a Loaf card, list or heading. Quotes and callouts
// hold more blocks, loaded by URL since a QML type can't contain itself.
Item {
    id: root

    property var block: ({})
    property var view: null
    property int nesting: 0
    // On a tinted card, inner cards need the next tone up.
    readonly property color cardColor: nesting > 0 ? theme.surfaceContainerHighest : theme.surfaceContainerHigh

    implicitHeight: body.item ? body.item.implicitHeight : 0

    function px(n) { return view ? view.px(n) : n; }

    Loader {
        id: body
        width: root.width
        sourceComponent: ({ heading: root.block.hero ? hero : heading, text: paragraph, code: code, table: table,
                            quote: quote, callout: callout, list: list, images: images, props: props,
                            rule: rule })[root.block.t] || null
    }

    component Nested: Column {
        id: nested
        property var blocks: []
        spacing: root.px(10)
        Repeater {
            model: nested.blocks
            Loader {
                required property var modelData
                width: nested.width
                Component.onCompleted: setSource("MarkdownBlock.qml", { block: modelData, view: root.view, nesting: root.nesting + 1 })
            }
        }
    }

    // The first title opens the page as a tonal banner.
    Component {
        id: hero
        Rectangle {
            implicitHeight: heroText.implicitHeight + root.px(44)
            radius: theme.radiusXl
            color: theme.primaryContainer
            // Clipping follows the box, not the round corners, so mask the shapes.
            Item {
                id: heroShapes
                anchors.fill: parent
                layer.enabled: true
                layer.effect: OpacityMask {
                    maskSource: Rectangle { width: heroShapes.width; height: heroShapes.height; radius: theme.radiusXl }
                }
                MaterialShape {
                    width: parent.height * 1.25
                    height: width
                    x: parent.width - width * 0.72
                    y: -height * 0.18
                    shape: MaterialShape.Cookie9Sided
                    color: theme.primary
                    opacity: 0.22
                }
                MaterialShape {
                    width: root.px(34)
                    height: width
                    x: parent.width - parent.height * 1.2
                    y: parent.height - height * 0.8
                    shape: MaterialShape.Clover4Leaf
                    color: theme.primary
                    opacity: 0.3
                }
            }
            MarkdownText {
                id: heroText
                view: root.view
                x: root.px(24)
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - x * 2
                text: root.block.html
                color: theme.primaryContainerFg
                font.pixelSize: root.px(28)
                font.weight: Font.Bold
            }
        }
    }

    Component {
        id: heading
        Item {
            readonly property int level: root.block.level
            readonly property real gapAbove: root.px(level <= 2 ? 14 : 6)
            implicitHeight: headingText.implicitHeight + gapAbove
            MaterialShape {
                id: mark
                visible: parent.level <= 2
                width: root.px(parent.level === 1 ? 22 : 18)
                height: width
                y: parent.gapAbove + (headingText.implicitHeight - height) / 2
                shape: [MaterialShape.Cookie4Sided, MaterialShape.Sunny, MaterialShape.Clover4Leaf,
                        MaterialShape.Cookie9Sided, MaterialShape.Flower, MaterialShape.SoftBurst][(root.block.order || 0) % 6]
                color: theme.primary
            }
            MarkdownText {
                id: headingText
                view: root.view
                x: mark.visible ? mark.width + root.px(10) : 0
                y: parent.gapAbove
                width: parent.width - x
                text: root.block.html
                color: parent.level >= 5 ? theme.textMuted : theme.textMain
                font.pixelSize: root.px([26, 21, 17, 15, 14, 13][parent.level - 1])
                font.weight: parent.level <= 2 ? Font.Bold : Font.DemiBold
            }
        }
    }

    Component {
        id: paragraph
        MarkdownText { view: root.view; text: root.block.html }
    }

    Component {
        id: code
        Rectangle {
            implicitHeight: codeColumn.implicitHeight + root.px(12)
            radius: theme.radiusL
            color: root.cardColor
            Column {
                id: codeColumn
                width: parent.width
                Item {
                    width: parent.width
                    height: root.px(42)
                    Rectangle {
                        x: root.px(12)
                        anchors.verticalCenter: parent.verticalCenter
                        width: langText.implicitWidth + root.px(20)
                        height: root.px(24)
                        radius: height / 2
                        color: theme.secondaryContainer
                        Text {
                            id: langText
                            anchors.centerIn: parent
                            text: root.block.lang || qsTr("Code")
                            color: theme.secondaryContainerFg
                            font.family: theme.fontFamily
                            font.pixelSize: root.px(11)
                            font.weight: Font.DemiBold
                        }
                    }
                    TopIconButton {
                        id: copyButton
                        property bool done: false
                        anchors.right: parent.right
                        anchors.rightMargin: root.px(6)
                        anchors.verticalCenter: parent.verticalCenter
                        small: true
                        iconName: done ? "check" : "copy"
                        accessibleName: qsTr("Copy Code")
                        onClicked: { nativeBridge.setClipboardText(root.block.text); done = true; copied.restart(); }
                        Timer { id: copied; interval: 1400; onTriggered: copyButton.done = false }
                    }
                }
                MarkdownText {
                    id: codeText
                    view: root.view
                    width: parent.width
                    leftPadding: root.px(16)
                    rightPadding: root.px(16)
                    bottomPadding: root.px(6)
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.WrapAtWordBoundaryOrAnywhere
                    text: root.block.text
                    font.family: theme.monoFont
                    font.pixelSize: root.px(13)
                    SyntaxHighlighter {
                        document: codeText.textDocument
                        language: root.view.languageFor(root.block.lang)
                        keywordColor: theme.syntaxKeyword
                        stringColor: theme.syntaxString
                        numberColor: theme.syntaxNumber
                        commentColor: theme.textMuted
                        typeColor: theme.isDark ? theme.secondaryContainerFg : theme.primaryContainerFg
                    }
                }
            }
        }
    }

    Component {
        id: table
        Rectangle {
            id: tableCard
            readonly property int columns: root.block.head.length
            implicitHeight: grid.implicitHeight + root.px(12)
            radius: theme.radiusL
            color: root.cardColor
            Rectangle {
                x: root.px(6)
                y: root.px(6)
                width: parent.width - x * 2
                height: cells.count > 0 && cells.itemAt(0) ? cells.itemAt(0).height : 0
                radius: Math.max(theme.radiusL - root.px(6), 0)
                color: theme.secondaryContainer
            }
            GridLayout {
                id: grid
                x: root.px(6)
                y: root.px(6)
                width: parent.width - x * 2
                columns: tableCard.columns
                rowSpacing: 0
                columnSpacing: 0
                Repeater {
                    id: cells
                    model: root.block.rows.reduce(function(all, row) { return all.concat(row); }, root.block.head)
                    Item {
                        id: cell
                        required property int index
                        required property string modelData
                        readonly property bool head: index < tableCard.columns
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumWidth: root.px(48)
                        Layout.preferredWidth: natural.implicitWidth + root.px(28)
                        implicitHeight: cellText.implicitHeight + root.px(18)
                        Text { id: natural; visible: false; textFormat: Text.RichText; text: cell.modelData; font: cellText.font }
                        Rectangle {
                            visible: cell.index >= tableCard.columns * 2
                            width: parent.width
                            height: 1
                            color: theme.outlineAlpha(theme.outlineVariant)
                        }
                        MarkdownText {
                            id: cellText
                            view: root.view
                            x: root.px(14)
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - x * 2
                            text: cell.modelData
                            color: cell.head ? theme.secondaryContainerFg : theme.textMain
                            font.pixelSize: root.px(13)
                            font.weight: cell.head ? Font.DemiBold : Font.Normal
                            horizontalAlignment: ({ right: TextEdit.AlignRight, center: TextEdit.AlignHCenter })[root.block.align[cell.index % tableCard.columns]] || TextEdit.AlignLeft
                        }
                    }
                }
            }
        }
    }

    Component {
        id: quote
        Rectangle {
            implicitHeight: quoteBody.implicitHeight + root.px(28)
            radius: theme.radiusL
            color: root.cardColor
            Rectangle {
                x: root.px(10)
                y: root.px(12)
                width: root.px(4)
                height: parent.height - y * 2
                radius: width / 2
                color: theme.primary
            }
            Nested {
                id: quoteBody
                x: root.px(26)
                y: root.px(14)
                width: parent.width - x - root.px(16)
                blocks: root.block.blocks
            }
        }
    }

    Component {
        id: callout
        Rectangle {
            id: calloutCard
            readonly property string kind: root.block.kind
            readonly property var look: {
                if (/^(warning|attention)$/.test(kind))
                    return { icon: "warning", shape: MaterialShape.Triangle, bg: theme.isDark ? "#4a3b12" : "#f8e8bd", fg: theme.isDark ? "#f3d27a" : "#6b4e00" };
                if (/^(caution|danger|error|bug|failure|fail)$/.test(kind))
                    return { icon: kind === "bug" ? "bug" : "warning-octagon", shape: MaterialShape.SoftBurst, bg: theme.dangerContainer, fg: theme.danger };
                if (/^(tip|hint|success|check|done)$/.test(kind))
                    return { icon: /tip|hint/.test(kind) ? "lightbulb" : "check-circle", shape: MaterialShape.Sunny, bg: theme.isDark ? "#1f4030" : "#d3efdd", fg: theme.isDark ? "#8fd9ae" : "#14603a" };
                if (/^(question|help|faq)$/.test(kind))
                    return { icon: "question", shape: MaterialShape.Cookie9Sided, bg: theme.secondaryContainer, fg: theme.secondaryContainerFg };
                if (kind === "important")
                    return { icon: "chat-circle-dots", shape: MaterialShape.Clover4Leaf, bg: theme.primaryContainer, fg: theme.primaryContainerFg };
                return { icon: "info", shape: MaterialShape.Cookie4Sided, bg: theme.secondaryContainer, fg: theme.secondaryContainerFg };
            }
            implicitHeight: calloutBody.y + calloutBody.implicitHeight + root.px(calloutBody.implicitHeight > 0 ? 16 : 8)
            radius: theme.radiusL
            color: look.bg
            MaterialShape {
                id: badge
                x: root.px(14)
                y: root.px(12)
                width: root.px(32)
                height: width
                shape: calloutCard.look.shape
                color: Qt.rgba(calloutCard.look.fg.r, calloutCard.look.fg.g, calloutCard.look.fg.b, 0.18)
                LoafIcon { anchors.centerIn: parent; name: calloutCard.look.icon; size: root.px(17); color: calloutCard.look.fg }
            }
            MarkdownText {
                id: calloutTitle
                view: root.view
                x: badge.x + badge.width + root.px(12)
                anchors.verticalCenter: badge.verticalCenter
                width: parent.width - x - root.px(16)
                text: root.block.title || (calloutCard.kind.charAt(0).toUpperCase() + calloutCard.kind.slice(1))
                color: calloutCard.look.fg
                font.weight: Font.DemiBold
            }
            Nested {
                id: calloutBody
                x: calloutTitle.x
                y: badge.y + badge.height + root.px(4)
                width: calloutTitle.width
                blocks: root.block.blocks
            }
        }
    }

    Component {
        id: list
        Column {
            spacing: root.px(7)
            Repeater {
                model: root.block.items
                Item {
                    id: entry
                    required property var modelData
                    readonly property bool task: modelData.kind === "todo" || modelData.kind === "done"
                    readonly property real lineHeight: root.px(14) * 1.35
                    width: parent.width
                    implicitHeight: Math.max(entryText.implicitHeight, lineHeight)
                    Item {
                        id: marker
                        x: root.px(4 + entry.modelData.depth * 24)
                        width: root.px(22)
                        height: entry.lineHeight
                        MaterialShape {
                            anchors.centerIn: parent
                            visible: entry.modelData.kind === "bullet"
                            width: root.px(entry.modelData.depth === 0 ? 9 : 8)
                            height: width
                            shape: [MaterialShape.Cookie4Sided, MaterialShape.Circle, MaterialShape.Diamond][entry.modelData.depth % 3]
                            color: entry.modelData.depth === 0 ? theme.accentText : theme.textMuted
                        }
                        Rectangle {
                            anchors.centerIn: parent
                            visible: entry.modelData.kind === "number"
                            width: Math.max(height, number.implicitWidth + root.px(10))
                            height: root.px(20)
                            radius: height / 2
                            color: theme.secondaryContainer
                            Text {
                                id: number
                                anchors.centerIn: parent
                                text: entry.modelData.label
                                color: theme.secondaryContainerFg
                                font.family: theme.fontFamily
                                font.pixelSize: root.px(11)
                                font.weight: Font.DemiBold
                            }
                        }
                        Rectangle {
                            anchors.centerIn: parent
                            visible: entry.task
                            width: root.px(18)
                            height: width
                            radius: root.px(6)
                            color: entry.modelData.kind === "done" ? theme.primary : "transparent"
                            border.width: entry.modelData.kind === "done" ? 0 : 2
                            border.color: theme.outline
                            LoafIcon {
                                anchors.centerIn: parent
                                visible: entry.modelData.kind === "done"
                                name: "check"
                                size: root.px(12)
                                color: theme.primaryFg
                            }
                        }
                    }
                    MarkdownText {
                        id: entryText
                        view: root.view
                        x: marker.x + marker.width + root.px(8)
                        width: parent.width - x
                        text: entry.modelData.html
                        color: entry.modelData.kind === "done" ? theme.textMuted : theme.textMain
                        font.strikeout: entry.modelData.kind === "done"
                    }
                }
            }
        }
    }

    Component {
        id: images
        Flow {
            id: flow
            spacing: root.px(8)
            Repeater {
                model: root.block.items
                Item {
                    id: picture
                    required property var modelData
                    readonly property bool remote: /^[a-z]+:\/\//i.test(modelData.src) && modelData.src.indexOf("file://") !== 0
                    readonly property bool shown: image.status === Image.Ready
                    readonly property real fit: shown ? Math.min(1, flow.width / image.implicitWidth) : 1
                    width: shown ? image.implicitWidth * fit : chip.width
                    height: shown ? image.implicitHeight * fit : chip.height
                    Image {
                        id: image
                        anchors.fill: parent
                        // Pictures on the web stay as a label: a preview must not
                        // tell a server that the file was opened.
                        source: picture.remote ? "" : root.view.resolve(picture.modelData.src)
                        fillMode: Image.PreserveAspectFit
                        asynchronous: true
                        mipmap: true
                        visible: false
                    }
                    Rectangle { id: mask; anchors.fill: parent; radius: Math.min(theme.radiusL, height / 4); visible: false }
                    OpacityMask { anchors.fill: parent; visible: picture.shown; source: image; maskSource: mask }
                    Rectangle {
                        id: chip
                        visible: !picture.shown
                        width: Math.min(chipRow.implicitWidth + root.px(22), flow.width)
                        height: root.px(28)
                        radius: height / 2
                        color: root.cardColor
                        Row {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: root.px(6)
                            LoafIcon { anchors.verticalCenter: parent.verticalCenter; name: picture.remote ? "globe" : "image"; size: root.px(14); color: theme.textMuted }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.min(implicitWidth, flow.width - root.px(46))
                                text: picture.modelData.alt || picture.modelData.src.split("/").pop()
                                elide: Text.ElideRight
                                color: theme.textMuted
                                font.family: theme.fontFamily
                                font.pixelSize: root.px(12)
                            }
                        }
                    }
                }
            }
        }
    }

    Component {
        id: props
        Rectangle {
            implicitHeight: propsColumn.implicitHeight + root.px(24)
            radius: theme.radiusL
            color: root.cardColor
            Column {
                id: propsColumn
                x: root.px(16)
                y: root.px(12)
                width: parent.width - x * 2
                spacing: root.px(6)
                Repeater {
                    model: root.block.rows
                    Row {
                        id: propRow
                        required property var modelData
                        width: propsColumn.width
                        spacing: root.px(12)
                        MarkdownText { view: root.view; width: parent.width * 0.28; textFormat: TextEdit.PlainText; text: propRow.modelData[0]; color: theme.textMuted; font.pixelSize: root.px(12) }
                        MarkdownText { view: root.view; width: parent.width * 0.72 - parent.spacing; textFormat: TextEdit.PlainText; text: propRow.modelData[1]; font.pixelSize: root.px(12) }
                    }
                }
            }
        }
    }

    Component {
        id: rule
        Item {
            implicitHeight: root.px(26)
            Row {
                anchors.centerIn: parent
                spacing: root.px(14)
                Repeater {
                    model: [MaterialShape.Cookie4Sided, MaterialShape.Sunny, MaterialShape.Cookie4Sided]
                    MaterialShape {
                        required property int modelData
                        width: root.px(10)
                        height: width
                        shape: modelData
                        color: theme.outline
                    }
                }
            }
        }
    }
}
