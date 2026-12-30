#!/usr/bin/env bash
# Builds the Qt 6 QMLTermWidget module used by the embedded terminal (F4).
# Usage: packaging/build-qmltermwidget.sh [output-dir]
# Output defaults to packaging/.qmltermwidget and holds a QMLTermWidget
# import directory that Loaf loads from <prefix>/lib/loaf/qml.
set -eo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$DIR/packaging/.qmltermwidget}"
REPO="https://github.com/Swordfish90/qmltermwidget.git"
REV="8913504fa2ebd220ebe7c680c32954e1b3c035c5"
PATCHES="$DIR/packaging/qmltermwidget/patches"

find_qmake() {
    if [ -n "${QMAKE:-}" ]; then
        echo "$QMAKE"
        return 0
    fi
    for candidate in "${QT_ROOT_DIR:+$QT_ROOT_DIR/bin/qmake}" qmake6 qmake /usr/lib/qt6/bin/qmake; do
        if [ -n "$candidate" ] && command -v "$candidate" >/dev/null 2>&1; then
            echo "$candidate"
            return 0
        fi
    done
    echo "qmake for Qt 6 not found; set QMAKE to its path." >&2
    return 1
}

QMAKE_BIN="$(find_qmake)"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

echo "Fetching QMLTermWidget $REV..."
git clone -q "$REPO" "$BUILD/src"
git -C "$BUILD/src" checkout -q "$REV"
for patch in "$PATCHES"/*.patch; do
    [ -f "$patch" ] || continue
    echo "Applying $(basename "$patch")..."
    git -C "$BUILD/src" apply "$patch"
done

mkdir -p "$BUILD/build"
(cd "$BUILD/build" && "$QMAKE_BIN" "$BUILD/src/qmltermwidget.pro" && make -j"${JOBS:-$(nproc)}")

rm -rf "$OUT"
mkdir -p "$OUT"
cp -r "$BUILD/build/QMLTermWidget" "$OUT/"
echo "QMLTermWidget built in $OUT"
