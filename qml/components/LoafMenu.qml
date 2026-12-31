import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import app.loaf

// LoafMenu -- Material 3 Expressive menu with model-driven rows, separators
// and cascading submenus.
//
// model entry shape:
//   { text, icon, shortcut, enabled, checkable, checked, danger,
//     separatorBefore, submenu: [ ...same shape... ], action: function() {},
//     stayOpen, field: { value: function() {}, placeholder, edited: function(text) {} } }
// `enabled` and `checked` may be functions, for rows that change while open.
LoafPopup {
    id: menu

    property var model: []
    // Each group of rows is a surface of its own, with a small gap between.
    drawSurface: false
    contentPadding: 0
    rowInset: groupPadding
    readonly property real groupPadding: 4
    readonly property real groupGap: 2
    readonly property real groupRadius: theme.scaledRadius(8)
    surfaceColor: theme.effectiveMenuOpacity >= 1.0 ? theme.menuSurface
        : Qt.rgba(theme.menuSurface.r, theme.menuSurface.g, theme.menuSurface.b, theme.effectiveMenuOpacity)
    castShadow: theme.effectiveMenuOpacity >= 1.0
    property real menuMinWidth: 208
    property real menuMaxWidth: 320
    property bool modelVisible: true
    // Long menus (app lists) scroll instead of running off the screen.
    property real maxMenuHeight: Math.round(winHeight() - 96)

    property int highlightIndex: -1
    property var parentMenu: null
    property var currentSubmenu: null
    property var pendingAction: null

    // Menus that are filled in rather than picked from: Tab moves too, the
    // header bar and text fields are part of the way, and Space picks.
    property bool formKeys: false
    property bool headerActive: false
    readonly property real fieldWidth: 116
    // Set while a submenu closes by keyboard, so its row stays the current one.
    property bool keepHighlight: false
    // The pointer is on the row that owns the open submenu.
    property bool submenuRowHovered: false
    // Over this menu or any submenu cascading from it.
    readonly property bool pointerInside: surfaceHovered
        || (currentSubmenu !== null && currentSubmenu.opened && currentSubmenu.pointerInside)

    onPointerInsideChanged: if (!pointerInside && parentMenu) parentMenu.hideSubmenuSoon()

    function valueOf(v) { return typeof v === "function" ? v() : v; }

    function rootMenu() {
        var m = menu;
        while (m && m.parentMenu)
            m = m.parentMenu;
        return m;
    }

    // Extra widgets appended below the model rows (View menu uses this) land in
    // contentHost via LoafPopup's inherited default property.

    // Width is computed imperatively (on model change) so the TextMetrics
    // measurement below never takes part in a property-binding loop. Consumers
    // that assign an explicit `width` take precedence over autoWidth.
    property real autoWidth: menu.menuMinWidth
    width: menu.autoWidth

    onModelChanged: menu.refreshWidth()
    Component.onCompleted: {
        menu.contentHost.spacing = menu.groupGap;
        menu.refreshWidth();
    }
    // Submenus are parented to the overlay (not to this menu), so they would
    // outlive it; destroy them together with their owner.
    Component.onDestruction: {
        if (menu.currentSubmenu) {
            var sm = menu.currentSubmenu;
            menu.currentSubmenu = null;
            sm.parentMenu = null;
            sm.destroy();
        }
    }

    function refreshWidth() {
        menu.autoWidth = menu.computeWidth();
    }

    property real lastClosedTime: 0

    onAboutToShow: menu.animateIn()

    onOpened: {
        menu.reposition();
        menu.highlightIndex = -1;
        menu.headerActive = false;
        rowsView.positionViewAtBeginning();
        keyHandler.forceActiveFocus();
    }

    onAboutToHide: menu.animateOut()

    onClosed: {
        menu.lastClosedTime = Date.now();
        menu.hideSubmenuNow();
        menu.resetRows();
        if (typeof menu.pendingAction === "function") {
            var act = menu.pendingAction;
            menu.pendingAction = null;
            try {
                act();
            } catch (e) {
                console.warn("LoafMenu: action failed: " + e);
            }
        }
    }

    TextMetrics { id: tmLabel; font.pixelSize: theme.fs(14) }
    TextMetrics { id: tmShortcut; font.pixelSize: theme.fs(11) }

    function computeMeasuredWidth() {
        if (typeof tmLabel === "undefined" || !tmLabel)
            return 0;
        var opts = menu.model;
        var maxW = 0;
        if (opts && opts.length) {
            for (var i = 0; i < opts.length; i++) {
                var it = opts[i];
                if (!it || !it.text)
                    continue;
                tmLabel.text = String(it.text);
                var w = 40; // left + right row margins
                if (it.icon && String(it.icon).length > 0)
                    w += 32;
                w += tmLabel.advanceWidth;
                if (it.shortcut && String(it.shortcut).length > 0) {
                    tmShortcut.text = String(it.shortcut);
                    w += tmShortcut.advanceWidth + 12;
                }
                if (it.submenu && it.submenu.length > 0)
                    w += 18;
                if (it.field)
                    w += menu.fieldWidth + 8;
                maxW = Math.max(maxW, w);
            }
        }
        return maxW;
    }

    function computeWidth() {
        var cw = Math.max(menu.computeMeasuredWidth(), menu.menuMinWidth - 2 * menu.contentPadding);
        return Math.min(menu.menuMaxWidth, Math.ceil(cw + 2 * menu.contentPadding));
    }

    function computeHeight() {
        var opts = menu.model;
        var total = 2 * menu.contentPadding;
        if (menu.headerBar && menu.headerBar.visible)
            total += menu.headerBar.implicitHeight + 12 + menu.groupGap;
        if (!opts || opts.length === 0) {
            // Static-child menus have no model rows. Measure their children so
            // reposition() still keeps them inside the window.
            if (contentHost && contentHost.children) {
                for (var j = 0; j < contentHost.children.length; ++j) {
                    var ch = contentHost.children[j];
                    if (!ch || !ch.visible || ch === rowsView || ch === headerHost)
                        continue;
                    total += Math.max(0, ch.implicitHeight > 0 ? ch.implicitHeight : (ch.height || 0)) + 4;
                }
            }
            return Math.min(total, menu.maxMenuHeight);
        }
        total += 2 * menu.groupPadding;
        for (var i = 0; i < opts.length; ++i) {
            total += 44;
            if (i > 0 && opts[i] && opts[i].separatorBefore)
                total += menu.groupGap + 2 * menu.groupPadding;
        }
        return Math.min(total, menu.maxMenuHeight);
    }

    function animatableRows() {
        var out = [];
        var kids = rowsView.contentItem ? rowsView.contentItem.children : [];
        for (var i = 0; i < kids.length; i++) {
            var c = kids[i];
            if (c && c.visible && (typeof c.playPop === "function" || typeof c.popIn === "function"))
                out.push(c);
        }
        if (contentHost && contentHost.children) {
            for (var j = 0; j < contentHost.children.length; j++) {
                var ch = contentHost.children[j];
                if (ch && ch.visible && ch !== rowsView && (typeof ch.playPop === "function" || typeof ch.popIn === "function"))
                    out.push(ch);
            }
        }
        return out;
    }

    function animateIn() {
        if (!theme.animate)
            return;
        var list = menu.animatableRows();
        for (var i = 0; i < list.length; i++) {
            var item = list[i];
            var delay = Math.min(i * 18, 180);
            if (typeof item.playPop === "function")
                item.playPop(delay);
            else if (typeof item.popIn === "function")
                item.popIn(delay);
        }
    }

    function animateOut() {
        if (!theme.animate)
            return;
        var list = menu.animatableRows();
        for (var i = 0; i < list.length; i++) {
            var item = list[i];
            if (typeof item.playOut === "function")
                item.playOut(0);
            else if (typeof item.popOut === "function")
                item.popOut(0);
        }
    }

    function resetRows() {
        var list = menu.animatableRows();
        for (var i = 0; i < list.length; i++)
            list[i].reset();
    }

    function resolveSubmenu(entry) {
        if (!entry)
            return null;
        if (typeof entry.submenu === "function")
            entry.submenu = entry.submenu();
        return entry.submenu;
    }

    function activate(index) {
        var opts = menu.model;
        if (!opts || index < 0 || index >= opts.length)
            return;
        var it = opts[index];
        if (!it || menu.valueOf(it.enabled) === false)
            return;
        if (it.field) {
            menu.focusSlot(index + 1);
            return;
        }
        if (it.stayOpen) {
            if (typeof it.action === "function")
                it.action();
            return;
        }
        var sub = menu.resolveSubmenu(it);
        if (sub && sub.length > 0) {
            menu.openSubmenuAt(index);
            return;
        }
        // Close this menu and every parent first, then act: a dialog or an
        // inline editor opened by the action must not lose focus to a menu.
        // Actions run once the menu finishes closing so Qt Quick's popup focus
        // restoration cannot steal active focus from newly opened editors.
        var action = it.action;
        var root = menu.rootMenu();
        if (typeof action === "function") {
            if (root && (root.opened || root.visible))
                root.pendingAction = action;
            else
                action();
        }
        menu.closeChain();
    }

    function closeChain() {
        var m = menu;
        while (m) {
            var p = m.parentMenu;
            m.hideSubmenuNow();
            m.close();
            m = p;
        }
    }

    function rowWrapperFor(index) {
        rowsView.positionViewAtIndex(index, ListView.Contain);
        return rowsView.itemAtIndex(index);
    }

    function ensureSubmenu() {
        if (menu.currentSubmenu)
            return menu.currentSubmenu;
        // NOTE: LoafMenu must not reference itself as a static type (that breaks
        // loading), so nested menus are created dynamically at runtime instead.
        var parentItem = Overlay.overlay;
        if (!parentItem)
            parentItem = menu.parent;
        var obj = null;
        try {
            obj = Qt.createQmlObject("import QtQuick\nimport app.loaf\nLoafMenu { }",
                                     parentItem ? parentItem : menu, "LoafSubmenu");
        } catch (e) {
            console.warn("LoafMenu: could not create submenu: " + e);
            return null;
        }
        if (!obj)
            return null;
        obj.menuMinWidth = menu.menuMinWidth;
        obj.menuMaxWidth = menu.menuMaxWidth;
        obj.maxMenuHeight = menu.maxMenuHeight;
        obj.parentMenu = menu;
        obj.formKeys = menu.formKeys;
        if (parentItem)
            obj.parent = parentItem;
        obj.closed.connect(function() {
            if (menu.keepHighlight) {
                menu.keepHighlight = false;
                // The closed submenu hands the focus to the window, not to us.
                menu.focusSlot(menu.highlightIndex + 1);
            } else if (!menu.contentHovered)
                menu.highlightIndex = -1;
        });
        menu.currentSubmenu = obj;
        return obj;
    }

    function showSubmenu(anchorItem, submenuModel) {
        if (!submenuModel || submenuModel.length === 0) {
            menu.hideSubmenuSoon();
            return;
        }
        hideTimer.stop();
        var sm = menu.ensureSubmenu();
        if (!sm)
            return;
        // Sibling rows share the popup, so a deeper menu of the previous row has to go.
        if (sm.model !== submenuModel)
            sm.hideSubmenuNow();
        sm.model = submenuModel;
        sm.parentMenu = menu;
        sm.openAdjacentTo(anchorItem, menu);
        // The popup is already open when hopping between sibling submenus, so
        // Popup.aboutToShow never fires and the new rows would appear frozen.
        // Re-run the entrance curve after the delegates exist.
        if (sm.opened)
            Qt.callLater(function() { if (sm) sm.animateIn(); });
    }

    function openSubmenuAt(index) {
        var opts = menu.model;
        if (!opts || !opts[index])
            return;
        var sub = menu.resolveSubmenu(opts[index]);
        if (!sub || sub.length === 0)
            return;
        var wrap = menu.rowWrapperFor(index);
        menu.highlightIndex = index;
        menu.showSubmenu(wrap && wrap.rowItem ? wrap.rowItem : wrap, sub);
    }

    function hideSubmenuSoon() {
        if (menu.currentSubmenu && menu.currentSubmenu.opened)
            hideTimer.restart();
    }

    function hideSubmenuNow() {
        hideTimer.stop();
        if (menu.currentSubmenu && menu.currentSubmenu.opened)
            menu.currentSubmenu.close();
        if (!menu.contentHovered)
            menu.highlightIndex = -1;
    }

    function isNestedMenu() {
        return menu.parentMenu !== null && menu.parentMenu !== undefined;
    }

    // Keyboard position in a formKeys menu: 0 is the header bar, 1 the first row.
    function focusSlot(slot) {
        menu.headerActive = slot === 0;
        menu.highlightIndex = slot - 1;
        var wrap = slot > 0 ? menu.rowWrapperFor(slot - 1) : null;
        if (wrap && wrap.fieldItem) {
            wrap.fieldItem.forceActiveFocus();
            wrap.fieldItem.selectAll();
        } else {
            keyHandler.forceActiveFocus();
        }
    }

    function moveSlot(dir) {
        var opts = menu.model || [];
        var slots = opts.length + 1;
        var at = menu.headerActive ? 0 : (menu.highlightIndex >= 0 ? menu.highlightIndex + 1 : (dir > 0 ? -1 : 0));
        for (var step = 0; step < slots; step++) {
            at = (at + dir + slots) % slots;
            var usable = at === 0 ? !!(menu.headerBar && menu.headerBar.visible)
                : menu.valueOf(opts[at - 1].enabled) !== false;
            if (usable) {
                menu.focusSlot(at);
                return;
            }
        }
    }

    function stepHeader(dir) {
        var bar = menu.headerBar;
        var next = bar.currentIndex + dir;
        if (next < 0 || next >= bar.options.length)
            return;
        bar.value = bar.options[next].value;
        bar.selected(bar.value);
    }

    function moveHighlight(dir) {
        if (menu.formKeys) {
            menu.moveSlot(dir);
            return;
        }
        var opts = menu.model || [];
        if (opts.length === 0)
            return;
        var i = menu.highlightIndex;
        for (var step = 0; step < opts.length; step++) {
            i = (i + dir + opts.length) % opts.length;
            var it = opts[i];
            if (it && it.enabled !== false) {
                menu.highlightIndex = i;
                rowsView.positionViewAtIndex(i, ListView.Contain);
                return;
            }
        }
    }

    function activateHighlight() {
        if (menu.highlightIndex >= 0) {
            menu.activate(menu.highlightIndex);
            return;
        }
        if (menu.formKeys)
            return;
        if (menu.model && menu.model.length > 0)
            menu.activate(0);
    }

    function openHighlightSubmenu() {
        if (menu.highlightIndex >= 0)
            menu.openSubmenuAt(menu.highlightIndex);
    }

    function closeRecursive() {
        menu.hideSubmenuNow();
        var p = menu.parentMenu;
        menu.parentMenu = null;
        menu.close();
        if (p)
            p.close();
    }

    function handleEscape() {
        if (menu.isNestedMenu())
            menu.closeRecursive();
        else
            menu.close();
    }

    // Optional header rendered above the rows (e.g. the scope pill in the
    // View menu). Absent by default, then it takes no part in the layout.
    property Item headerBar: null
    property alias headerHostItem: headerHost

    Item {
        id: headerHost
        Layout.fillWidth: true
        visible: menu.headerBar !== null
        Layout.preferredHeight: visible ? menu.headerBar.implicitHeight + 12 : 0
        Component.onCompleted: {
            if (!menu.headerBar)
                return;
            menu.headerBar.parent = headerHost;
            menu.headerBar.anchors.left = headerHost.left;
            menu.headerBar.anchors.right = headerHost.right;
            menu.headerBar.anchors.leftMargin = 6;
            menu.headerBar.anchors.rightMargin = 6;
            menu.headerBar.anchors.verticalCenter = headerHost.verticalCenter;
        }

        LoafSegmentBg {
            anchors.fill: parent
            z: -1
            topRadius: menu.surfaceRadius
            bottomRadius: rowsView.visible ? menu.groupRadius : menu.surfaceRadius
            color: menu.surfaceColor
        }

        Rectangle {
            anchors.centerIn: parent
            width: parent.width - 6
            height: menu.headerBar ? menu.headerBar.height + 6 : 0
            visible: menu.headerActive
            radius: theme.pillRadius(width, height)
            color: "transparent"
            border.width: 2
            border.color: theme.primary
        }
    }

    // Rows live in a ListView: only visible rows are created (an app list
    // can hold hundreds of entries) and it scrolls past maxMenuHeight.
    ListView {
        id: rowsView
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(contentHeight, menu.maxMenuHeight)
        visible: menu.modelVisible && count > 0
        implicitHeight: Math.min(contentHeight, menu.maxMenuHeight)
        clip: contentHeight > height
        interactive: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds
        model: menu.model
        ScrollBar.vertical: ScrollBar { policy: rowsView.contentHeight > rowsView.height ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff }
        onContentHeightChanged: if (menu.opened) menu.reposition()

        delegate: Item {
            id: rowWrap
            width: rowsView.width
            height: gap + topPad + row.implicitHeight + bottomPad

            property var entry: modelData
            property int rowIndex: index
            property var rowItem: row
            readonly property Item fieldItem: fieldLoader.item

            readonly property bool startsGroup: rowIndex === 0 || (!!entry && entry.separatorBefore === true)
            readonly property bool endsGroup: {
                var next = menu.model ? menu.model[rowIndex + 1] : null;
                return !next || next.separatorBefore === true;
            }
            readonly property real gap: startsGroup && rowIndex > 0 ? menu.groupGap : 0
            readonly property real topPad: startsGroup ? menu.groupPadding : 0
            readonly property real bottomPad: endsGroup ? menu.groupPadding : 0
            readonly property real topCorner: !startsGroup ? 0
                : (rowIndex === 0 && !headerHost.visible ? menu.surfaceRadius : menu.groupRadius)
            readonly property real bottomCorner: !endsGroup ? 0
                : (rowIndex === rowsView.count - 1 ? menu.surfaceRadius : menu.groupRadius)

            function playPop(delayMs) { row.popIn(delayMs); }
            function playOut(delayMs) { row.popOut(delayMs); }
            function reset() { row.reset(); }

            LoafSegmentBg {
                y: rowWrap.gap + 3
                width: parent.width
                height: parent.height - rowWrap.gap
                visible: menu.castShadow && rowWrap.endsGroup
                topRadius: rowWrap.topCorner
                bottomRadius: rowWrap.bottomCorner
                color: theme.shadow
            }

            LoafSegmentBg {
                y: rowWrap.gap
                width: parent.width
                height: parent.height - rowWrap.gap
                topRadius: rowWrap.topCorner
                bottomRadius: rowWrap.bottomCorner
                color: menu.surfaceColor
            }

            LoafMenuItem {
                id: row
                x: menu.groupPadding
                y: rowWrap.gap + rowWrap.topPad
                width: parent.width - 2 * menu.groupPadding
                icon: rowWrap.entry && rowWrap.entry.icon ? rowWrap.entry.icon : ""
                iconUrl: rowWrap.entry && rowWrap.entry.iconUrl ? rowWrap.entry.iconUrl : ""
                text: rowWrap.entry && rowWrap.entry.text ? rowWrap.entry.text : ""
                shortcut: rowWrap.entry && rowWrap.entry.shortcut ? rowWrap.entry.shortcut : ""
                reason: rowWrap.entry && rowWrap.entry.reason ? rowWrap.entry.reason : ""
                danger: rowWrap.entry ? rowWrap.entry.danger === true : false
                enabled: rowWrap.entry ? menu.valueOf(rowWrap.entry.enabled) !== false : true
                checkable: rowWrap.entry ? rowWrap.entry.checkable === true : false
                checked: rowWrap.entry ? menu.valueOf(rowWrap.entry.checked) === true : false
                trailingSpace: fieldLoader.active ? menu.fieldWidth : 0
                hasSubmenu: {
                    if (!rowWrap.entry || !rowWrap.entry.submenu)
                        return false;
                    return typeof rowWrap.entry.submenu === "function"
                        || rowWrap.entry.submenu.length > 0;
                }
                highlighted: menu.highlightIndex === rowWrap.rowIndex
                firstInGroup: rowWrap.startsGroup
                lastInGroup: rowWrap.endsGroup

                onTriggered: menu.activate(rowWrap.rowIndex)
                onSubmenuHovered: menu.openSubmenuAt(rowWrap.rowIndex)
                onHoveredChanged: {
                    menu.submenuRowHovered = row.hovered && row.hasSubmenu;
                    if (row.hovered) {
                        menu.highlightIndex = rowWrap.rowIndex;
                        if (row.hasSubmenu)
                            menu.openSubmenuAt(rowWrap.rowIndex);
                        else
                            menu.hideSubmenuSoon();
                    } else {
                        if (row.hasSubmenu)
                            menu.hideSubmenuSoon();
                        if (!row.hasSubmenu || !menu.currentSubmenu || !menu.currentSubmenu.opened) {
                            if (menu.highlightIndex === rowWrap.rowIndex)
                                menu.highlightIndex = -1;
                        }
                    }
                }

                Loader {
                    id: fieldLoader
                    active: !!(rowWrap.entry && rowWrap.entry.field)
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    width: menu.fieldWidth
                    sourceComponent: LoafTextField {
                        height: 32
                        implicitHeight: 32
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 10
                        rightPadding: 10
                        verticalAlignment: TextInput.AlignVCenter
                        text: rowWrap.entry.field.value()
                        placeholderText: rowWrap.entry.field.placeholder
                        Accessible.name: rowWrap.entry.text
                        onTextEdited: rowWrap.entry.field.edited(text)
                        onActiveFocusChanged: if (activeFocus) {
                            menu.headerActive = false;
                            menu.highlightIndex = rowWrap.rowIndex;
                        }

                        function leave(dir, event) {
                            // The pointer may have moved the highlight meanwhile.
                            menu.highlightIndex = rowWrap.rowIndex;
                            menu.moveSlot(dir);
                            event.accepted = true;
                        }
                        Keys.onDownPressed: function(event) { leave(1, event); }
                        Keys.onUpPressed: function(event) { leave(-1, event); }
                        Keys.onTabPressed: function(event) { leave(1, event); }
                        Keys.onBacktabPressed: function(event) { leave(-1, event); }
                        Keys.onReturnPressed: function(event) { menu.closeChain(); event.accepted = true; }
                        Keys.onEnterPressed: function(event) { menu.closeChain(); event.accepted = true; }
                        Keys.onEscapePressed: function(event) { menu.handleEscape(); event.accepted = true; }
                    }
                }
            }
        }
    }

    // Focusable 0-height helper that owns menu keyboard handling.
    Item {
        id: keyHandler
        Layout.fillWidth: true
        Layout.preferredHeight: 0
        implicitHeight: 0
        focus: true

        Keys.onDownPressed: function(event) { menu.moveHighlight(1); event.accepted = true; }
        Keys.onUpPressed: function(event) { menu.moveHighlight(-1); event.accepted = true; }
        Keys.onReturnPressed: function(event) { menu.activateHighlight(); event.accepted = true; }
        Keys.onEnterPressed: function(event) { menu.activateHighlight(); event.accepted = true; }
        Keys.onTabPressed: function(event) { event.accepted = menu.formKeys; if (menu.formKeys) menu.moveSlot(1); }
        Keys.onBacktabPressed: function(event) { event.accepted = menu.formKeys; if (menu.formKeys) menu.moveSlot(-1); }
        Keys.onSpacePressed: function(event) { event.accepted = menu.formKeys; if (menu.formKeys) menu.activateHighlight(); }
        Keys.onRightPressed: function(event) {
            if (menu.headerActive)
                menu.stepHeader(1);
            else
                menu.openHighlightSubmenu();
            event.accepted = true;
        }
        Keys.onLeftPressed: function(event) {
            var up = menu.parentMenu;
            if (menu.headerActive) {
                menu.stepHeader(-1);
            } else if (menu.isNestedMenu()) {
                up.keepHighlight = up.formKeys;
                menu.close();
            }
            event.accepted = true;
        }
        Keys.onEscapePressed: function(event) { menu.handleEscape(); event.accepted = true; }
    }

    Timer {
        id: hideTimer
        interval: 220
        onTriggered: {
            var sm = menu.currentSubmenu;
            if (!sm || !sm.opened)
                return;
            if (menu.submenuRowHovered || sm.pointerInside)
                return;
            sm.close();
        }
    }
}
