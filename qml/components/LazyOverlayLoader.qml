pragma ComponentBehavior: Bound

import QtQuick

// Single-level lazy overlay Loader with automatic unload after close.
// Root IS Loader directly to add zero extra scene-graph nodes.
Loader {
    id: loader

    property int unloadDelayMs: 1500
    property bool canUnload: true
    active: false

    function openWith(methodName, args) {
        unloadTimer.stop();
        if (!active)
            active = true;
        if (item && typeof item[methodName] === "function")
            item[methodName].apply(item, args || []);
    }

    function scheduleUnload() {
        unloadTimer.restart();
    }

    function cancelUnload() {
        unloadTimer.stop();
    }

    Connections {
        target: loader.item
        ignoreUnknownSignals: true
        function onClosed() {
            unloadTimer.restart();
        }
    }

    Timer {
        id: unloadTimer
        interval: loader.unloadDelayMs
        onTriggered: {
            if (loader.canUnload && loader.item && !loader.item.visible)
                loader.active = false;
        }
    }
}
