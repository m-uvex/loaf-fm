import QtQuick
import QtQuick.Layouts
import Qt5Compat.GraphicalEffects
import M3Shapes
import app.loaf

// GitHub release notes as headed section cards. Text goes through MarkdownView;
// pictures are pulled out first, because MarkdownView never loads remote ones.
Column {
    id: root

    property string notes: ""
    property Flickable flick: null

    signal linkActivated(string link)

    spacing: 10

    readonly property var sections: parse(notes)

    function attribute(tag, name) {
        var m = new RegExp("\\s" + name + "\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))", "i").exec(tag);
        return m ? (m[2] || m[3] || m[4] || "").replace(/&amp;/g, "&") : "";
    }

    // Takes the pictures out of a stretch of Markdown, adding them to `found`.
    function takeImages(text, found) {
        function add(src, alt, width, link) {
            found.push({ src: src, alt: alt || "", width: width || "", link: link || "" });
            return "";
        }
        function tag(img, link) {
            var src = attribute(img, "src");
            return src ? add(src, attribute(img, "alt"), attribute(img, "width"), link) : "";
        }
        return text
            .replace(/\[!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?[^)]*\)\]\(\s*<?([^)\s>]+)>?[^)]*\)/g,
                     function(all, alt, src, link) { return add(src, alt, "", link); })
            .replace(/!\[([^\]]*)\]\(\s*<?([^)\s>]+)>?[^)]*\)/g,
                     function(all, alt, src) { return add(src, alt); })
            .replace(/<a\b[^>]*>\s*<img\b[^>]*>\s*<\/a>/gi,
                     function(all) { return tag(/<img\b[^>]*>/i.exec(all)[0], attribute(/<a\b[^>]*>/i.exec(all)[0], "href")); })
            .replace(/<img\b[^>]*>/gi, function(all) { return tag(all, ""); });
    }

    function plain(title) {
        return title.replace(/!\[[^\]]*\]\([^)]*\)/g, "")
            .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")
            .replace(/<[^>]*>/g, "")
            .replace(/\*\*|__|~~|`/g, "")
            .trim();
    }

    function parse(source) {
        var out = [{ title: "", level: 0, parts: [] }];
        var buffer = [], fence = "", comment = false;
        function section() { return out[out.length - 1]; }
        function flush() {
            var text = buffer.join("\n").replace(/^\n+|\s+$/g, "");
            if (text.length > 0)
                section().parts.push({ text: text, images: null });
            buffer = [];
        }
        source.replace(/\r/g, "").split("\n").forEach(function(line) {
            if (fence) {
                buffer.push(line);
                if (line.trim().indexOf(fence) === 0)
                    fence = "";
                return;
            }
            if (comment) {
                var end = line.indexOf("-->");
                if (end < 0)
                    return;
                line = line.slice(end + 3);
                comment = false;
            }
            var open = /^\s*(```+|~~~+)/.exec(line);
            if (open) {
                fence = open[1];
                buffer.push(line);
                return;
            }
            line = line.replace(/<!--.*?-->/g, "");
            var start = line.indexOf("<!--");
            if (start >= 0 && line.slice(0, start).indexOf("`") < 0) {
                line = line.slice(0, start);
                comment = true;
            }
            var heading = /^ {0,3}(#{1,3})\s+(.+?)(\s+#+)?\s*$/.exec(line);
            if (heading) {
                flush();
                out.push({ title: plain(heading[2]), level: heading[1].length, parts: [] });
                return;
            }
            var found = [];
            // Table rows stay whole, and so does anything inside inline code.
            var rest = /^\s*\|/.test(line) ? line
                : line.split(/(`[^`]*`)/).map(function(piece, i) { return i % 2 ? piece : takeImages(piece, found); }).join("");
            if (found.length === 0) {
                buffer.push(line);
                return;
            }
            var left = rest.replace(/<\/?(p|div|a|picture|source|br|center|sub|span)\b[^>]*>/gi, "");
            if (!/^[\s>*+-]*(\d+[.)])?\s*$/.test(left))
                buffer.push(rest);
            flush();
            var last = section().parts[section().parts.length - 1];
            if (last && last.images)
                last.images = last.images.concat(found);
            else
                section().parts.push({ text: "", images: found });
        });
        flush();
        return out.filter(function(s) { return s.title.length > 0 || s.parts.length > 0; });
    }

    component Picture: Item {
        id: picture
        property var info: ({})
        property real room: 0
        signal opened(string link)
        readonly property bool loadable: /^https:\/\//i.test(info.src || "")
        readonly property Item image: loader.item
        readonly property bool ready: !!image && image.status === Image.Ready && image.implicitWidth > 0
        readonly property bool failed: !loadable || (!!image && image.status === Image.Error)
        // The width an HTML tag asked for, in pixels or percent.
        readonly property real asked: {
            var n = parseFloat(info.width);
            if (!(n > 0))
                return 0;
            return String(info.width).indexOf("%") > 0 ? room * n / 100 : n;
        }
        readonly property real shownWidth: {
            if (!ready)
                return room;
            var w = Math.min(room, asked > 0 ? asked : image.implicitWidth);
            // Tall phone screenshots would fill several screens at full width.
            return Math.min(w, 560 * image.implicitWidth / image.implicitHeight);
        }
        width: failed ? fallback.implicitWidth : shownWidth
        height: failed ? fallback.implicitHeight
            : (ready ? shownWidth * image.implicitHeight / image.implicitWidth : 120)

        function openTarget() {
            var target = info.link || info.src;
            if (/^https?:\/\//i.test(target))
                picture.opened(target);
        }

        Component {
            id: still
            Image {
                source: picture.info.src
                asynchronous: true
                mipmap: true
                fillMode: Image.PreserveAspectFit
            }
        }
        Component {
            id: moving
            AnimatedImage {
                source: picture.info.src
                asynchronous: true
                fillMode: Image.PreserveAspectFit
            }
        }

        Rectangle {
            anchors.fill: parent
            visible: !picture.ready && !picture.failed
            radius: theme.radiusL
            color: theme.surfaceContainerHigh
            LoafShapeLoader {
                anchors.centerIn: parent
                running: parent.visible && picture.visible
            }
        }
        Loader {
            id: loader
            anchors.fill: parent
            visible: picture.ready
            active: picture.loadable
            sourceComponent: /\.gif([?#]|$)/i.test(picture.info.src || "") ? moving : still
            layer.enabled: picture.ready
            layer.effect: OpacityMask {
                maskSource: Rectangle {
                    width: loader.width
                    height: loader.height
                    radius: Math.min(theme.radiusL, height / 4)
                }
            }
        }
        MouseArea {
            anchors.fill: parent
            visible: picture.ready
            cursorShape: Qt.PointingHandCursor
            onClicked: picture.openTarget()
        }
        LoafButton {
            id: fallback
            visible: picture.failed
            width: Math.min(implicitWidth, picture.room)
            icon: "image"
            variant: "tonal"
            text: {
                var alt = picture.info.alt || qsTr("Picture");
                return alt.length > 48 ? alt.slice(0, 47) + "…" : alt;
            }
            onClicked: picture.openTarget()
        }
    }

    Repeater {
        model: root.sections
        Column {
            id: block
            required property var modelData
            required property int index
            width: root.width
            spacing: 8

            Item {
                visible: block.modelData.title.length > 0
                width: parent.width
                height: heading.implicitHeight + (block.index > 0 ? 6 : 0)
                MaterialShape {
                    id: mark
                    width: theme.fs(block.modelData.level < 3 ? 18 : 12)
                    height: width
                    anchors.verticalCenter: heading.verticalCenter
                    shape: [MaterialShape.Cookie4Sided, MaterialShape.Sunny, MaterialShape.Clover4Leaf,
                            MaterialShape.Cookie9Sided, MaterialShape.Flower, MaterialShape.SoftBurst][block.index % 6]
                    color: theme.primary
                }
                Text {
                    id: heading
                    x: mark.width + 10
                    anchors.bottom: parent.bottom
                    width: parent.width - x
                    text: block.modelData.title
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: theme.textMain
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fs([21, 19, 15][Math.max(0, block.modelData.level - 1)])
                    font.weight: block.modelData.level < 3 ? Font.Bold : Font.DemiBold
                }
            }

            LoafCard {
                visible: block.modelData.parts.length > 0
                width: parent.width
                padding: 16

                Column {
                    id: content
                    Layout.fillWidth: true
                    spacing: 12

                    Repeater {
                        model: block.modelData.parts
                        Column {
                            id: part
                            required property var modelData
                            width: content.width

                            MarkdownView {
                                visible: !part.modelData.images
                                width: parent.width
                                text: part.modelData.text
                                flick: root.flick
                                onLinkActivated: function(link) { root.linkActivated(link); }
                            }
                            Flow {
                                visible: !!part.modelData.images
                                width: parent.width
                                spacing: 8
                                Repeater {
                                    model: part.modelData.images || []
                                    Picture {
                                        required property var modelData
                                        info: modelData
                                        room: part.width
                                        onOpened: function(link) { root.linkActivated(link); }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
