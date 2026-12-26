import QtQuick
import QtQuick.Layouts
import app.loaf

// A pill that holds a few icon buttons, like the toolbar chips up top.
Rectangle {
    id: root
    default property alias buttons: row.data
    // Its buttons show their tooltips even when tooltips are turned off.
    property bool alwaysTips: false
    Component.onCompleted: {
        for (var i = 0; i < row.children.length; ++i) {
            if (row.children[i].tonal === undefined)
                continue;
            row.children[i].tonal = true;
            if (alwaysTips)
                row.children[i].alwaysTip = true;
        }
    }
    implicitWidth: row.implicitWidth + 8
    implicitHeight: 44
    radius: height / 2
    color: theme.secondaryContainer
    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: 2
    }
}
