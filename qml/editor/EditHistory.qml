import QtQuick

// Undo and redo over one plain object, kept as JSON snapshots.
QtObject {
    id: root

    property string state: "{}"
    property string savedState: "{}"
    property var undoStack: []
    property var redoStack: []
    readonly property var value: JSON.parse(state)
    readonly property bool dirty: state !== savedState
    readonly property bool canUndo: undoStack.length > 0
    readonly property bool canRedo: redoStack.length > 0

    function reset(value) {
        state = JSON.stringify(value);
        savedState = state;
        undoStack = [];
        redoStack = [];
    }
    function markSaved() { savedState = state; }
    // A copy of the current value, safe to change and push back.
    function edit() { return JSON.parse(state); }
    function push(value) {
        var next = JSON.stringify(value);
        if (next === state)
            return;
        undoStack = undoStack.concat([state]);
        redoStack = [];
        state = next;
    }
    function undo() {
        if (!canUndo) return;
        redoStack = redoStack.concat([state]);
        state = undoStack[undoStack.length - 1];
        undoStack = undoStack.slice(0, -1);
    }
    function redo() {
        if (!canRedo) return;
        undoStack = undoStack.concat([state]);
        state = redoStack[redoStack.length - 1];
        redoStack = redoStack.slice(0, -1);
    }
}
