#!/usr/bin/env bash
# ==============================================================================
# Loaf Installation, Update, Uninstall & Run Script
#
# Official install:
#   curl -sSL https://raw.githubusercontent.com/m-uvex/loaf/main/install.sh | bash
#
# Options:
#   curl -sSL ... | bash -s -- --tarball     # Force standalone tarball install
#   curl -sSL ... | bash -s -- --update      # Update to latest stable release
#   curl -sSL ... | bash -s -- --uninstall   # Uninstall Loaf
#   curl -sSL ... | bash -s -- --try         # Ephemeral test run without installing
#
# Environment variables:
#   LOAF_OS_SPOOF  Override /etc/os-release ID for testing (e.g. LOAF_OS_SPOOF=ubuntu)
#   PREFIX         Install prefix for tarball installs (default: $HOME/.local)
# ==============================================================================

if [ -z "${BASH_VERSION:-}" ]; then
    echo "This installer requires bash. Run: curl -sSL ... | bash" >&2
    exit 1
fi

set -eo pipefail

REPO="m-uvex/loaf"
GITHUB="https://github.com"

RESET='\033[0m'
BOLD='\033[1m'
DIM='\033[2m'
CYAN='\033[38;5:38m'
AMBER='\033[38;5:214m'
GREEN='\033[38;5:78m'
RED='\033[38;5:203m'
MUTED='\033[38;5:246m'

print_banner() {
    echo -e "${AMBER}${BOLD}"
    echo "___       ________  ________  ________ "
    echo "|\  \     |\   __  \|\   __  \|\  _____\:"
    echo "\ \  \    \ \  \|\  \ \  \|\  \ \  \__/ "
    echo " \ \  \    \ \  \\\  \ \   __  \ \   __\ "
    echo "  \ \  \____\ \  \\\  \ \  \ \  \ \  \_| "
    echo "   \ \_______\ \_______\ \__\ \__\ \__\ "
    echo "    \|_______|\|_______|\|__|\|__|\|__| "
    echo -e "${RESET}${DIM} Loaf File Manager Installer${RESET}"
    echo -e "${MUTED} ----------------------------------------${RESET}"
}

detect_os() {
    OS_LIKE=""
    if [ -n "${LOAF_OS_SPOOF:-}" ]; then
        echo -e "${AMBER}[!] OS Spoofer active: spoofing ID as '$LOAF_OS_SPOOF'${RESET}"
        OS_ID="$LOAF_OS_SPOOF"
        OS_NAME="Spoofed $LOAF_OS_SPOOF"
        return
    fi

    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS_ID="${ID:-unknown}"
        OS_NAME="${PRETTY_NAME:-$ID}"
        OS_LIKE="${ID_LIKE:-}"
    elif [ "$(uname)" = "Darwin" ]; then
        OS_ID="macos"
        OS_NAME="macOS"
    else
        OS_ID="unknown"
        OS_NAME="Unknown OS"
    fi
}

check_nixos() {
    if [ "$OS_ID" = "nixos" ]; then
        echo -e "\n${CYAN}================================================================${RESET}"
        echo -e "${CYAN}${BOLD}  NixOS Detected (${OS_NAME})${RESET}"
        echo -e "${CYAN}================================================================${RESET}"
        echo -e "NixOS uses declarative packages. To run or install Loaf on NixOS:\n"
        echo -e "  Run ephemerally:   ${GREEN}nix run github:${REPO}${RESET}"
        echo -e "  Add to flake.nix:  ${GREEN}inputs.loaf.url = \"github:${REPO}\";${RESET}"
        echo -e "                     ${GREEN}environment.systemPackages = [ inputs.loaf.packages.\${pkgs.system}.default ];${RESET}\n"
        echo -e "See the README for complete NixOS instructions."
        echo -e "${CYAN}================================================================${RESET}"
        exit 0
    fi
}

detect_arch() {
    local machine_arch
    machine_arch="$(uname -m)"
    case "$machine_arch" in
        x86_64|amd64)
            ARCH="x86_64"
            BINARY_ARCH="x86_64"
            DEB_ARCH="amd64"
            ;;
        aarch64|arm64)
            ARCH="aarch64"
            BINARY_ARCH="aarch64"
            DEB_ARCH="arm64"
            ;;
        *)
            echo -e "${RED}Error: Unsupported architecture: $machine_arch${RESET}"
            exit 1
            ;;
    esac
}

detect_pkg_family() {
    PKG_FAMILY="none"
    RPM_FRONTEND="dnf"

    local probe
    for probe in "$OS_ID" $OS_LIKE; do
        case "$probe" in
            debian|ubuntu|linuxmint|pop|elementary|kali|raspbian|neon|zorin)
                PKG_FAMILY="deb"; break ;;
            arch|archlinux|manjaro|endeavouros|cachyos|artix|garuda)
                PKG_FAMILY="pacman"; break ;;
            fedora|rhel|centos|rocky|almalinux|nobara)
                PKG_FAMILY="rpm"; RPM_FRONTEND="dnf"; break ;;
            opensuse*|sles|suse)
                PKG_FAMILY="rpm"; RPM_FRONTEND="zypper"; break ;;
        esac
    done
}

determine_prefix() {
    if [ "${SYSTEM_INSTALL:-0}" -eq 1 ] || [ "${EUID:-$(id -u)}" -eq 0 ]; then
        PREFIX="${PREFIX:-/usr/local}"
    else
        PREFIX="${PREFIX:-$HOME/.local}"
    fi
}

as_root() {
    if [ "${EUID:-$(id -u)}" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        echo -e "${RED}Error: '$1' requires root privileges, but sudo is unavailable.${RESET}"
        exit 1
    fi
}

as_owner() {
    if [ "${SYSTEM_INSTALL:-0}" -eq 1 ]; then
        as_root "$@"
    else
        "$@"
    fi
}

package_installed() {
    case "${PKG_FAMILY:-none}" in
        deb)    command -v dpkg >/dev/null 2>&1 && dpkg -s loaf >/dev/null 2>&1 && return 0 ;;
        rpm)    command -v rpm >/dev/null 2>&1 && rpm -q loaf >/dev/null 2>&1 && return 0 ;;
        pacman) command -v pacman >/dev/null 2>&1 && pacman -Q loaf >/dev/null 2>&1 && return 0 ;;
    esac
    return 1
}

check_installed() {
    package_installed || [ -f "$PREFIX/bin/loaf" ]
}

RELEASE_TAG=""
# The releases/latest redirect skips drafts and prereleases and, unlike the
# API, has no rate limit.
resolve_release_tag() {
    if [ -n "$RELEASE_TAG" ]; then
        return 0
    fi
    if [ "${VERSION_TAG:-}" = "nightly" ]; then
        RELEASE_TAG="nightly"
        return 0
    fi
    local url
    url="$(curl -fsSL --max-time 30 -o /dev/null -w '%{url_effective}' "$GITHUB/$REPO/releases/latest" || true)"
    case "$url" in
        */releases/tag/v*) RELEASE_TAG="${url##*/}" ;;
        *)
            echo -e "${RED}Error: Could not find the latest release on GitHub.${RESET}"
            return 1
            ;;
    esac
}

# Exact asset names: the nightly release uses "nightly" where a stable one
# carries its version.
asset_name() {
    local kind="$1" ver="${RELEASE_TAG#v}"
    case "$PKG_FAMILY-$kind" in
        deb-native)
            if [ "$ver" = "nightly" ]; then echo "loaf_nightly_${DEB_ARCH}.deb"
            else echo "loaf_${ver}_${DEB_ARCH}.deb"; fi ;;
        pacman-native)
            if [ "$ver" = "nightly" ]; then echo "loaf-nightly-${BINARY_ARCH}.pkg.tar.zst"
            else echo "loaf-${ver}-1-${BINARY_ARCH}.pkg.tar.zst"; fi ;;
        rpm-native)
            if [ "$ver" = "nightly" ]; then echo "loaf-nightly.${BINARY_ARCH}.rpm"
            else echo "loaf-${ver}-1.${BINARY_ARCH}.rpm"; fi ;;
        *-appimage) echo "Loaf-${RELEASE_TAG}-${BINARY_ARCH}.AppImage" ;;
        *) echo "loaf-${RELEASE_TAG}-linux-${BINARY_ARCH}.tar.gz" ;;
    esac
}

# A file that does not match its published checksum is never installed.
verify_checksum() {
    local file="$1" name="$2" sums="SHA256SUMS" expected
    [ "$BINARY_ARCH" = "x86_64" ] || sums="SHA256SUMS-$BINARY_ARCH"
    expected="$(curl -fsSL --max-time 30 "$GITHUB/$REPO/releases/download/$RELEASE_TAG/$sums" 2>/dev/null \
        | awk -v n="$name" '$2 == n || $2 == "*" n { print $1; exit }')" || true
    if [ -z "$expected" ]; then
        echo -e "${RED}Error: $sums has no checksum for $name.${RESET}"
        return 1
    fi
    if [ "$(sha256sum "$file" | awk '{print $1}')" != "$expected" ]; then
        echo -e "${RED}Error: $name does not match its published checksum.${RESET}"
        return 1
    fi
}

download_asset() {
    local dest="$1" kind="$2"
    ASSET_FILE=""
    SRC_ROOT=""

    resolve_release_tag || return 1

    local filename url
    filename="$(asset_name "$kind")"
    url="$GITHUB/$REPO/releases/download/$RELEASE_TAG/$filename"
    echo -e "${CYAN}[*] Downloading $filename...${RESET}"
    if ! curl -fSL --progress-bar "$url" -o "$dest/$filename"; then
        echo -e "${RED}Error: Failed to download $url${RESET}"
        return 1
    fi
    verify_checksum "$dest/$filename" "$filename" || return 1

    ASSET_FILE="$dest/$filename"

    if [ "$kind" = "tarball" ]; then
        echo -e "${CYAN}[*] Extracting $filename...${RESET}"
        tar -xzf "$ASSET_FILE" -C "$dest"
        SRC_ROOT="$(find "$dest" -maxdepth 3 -type f -path '*/bin/loaf' 2>/dev/null | head -n 1 | xargs -r dirname | xargs -r dirname)"
        [ -n "$SRC_ROOT" ] && [ -f "$SRC_ROOT/bin/loaf" ] || return 1
    fi

    return 0
}

install_native_package() {
    local pkgfile="$1"
    echo -e "${CYAN}[*] Installing $(basename "$pkgfile") via system package manager...${RESET}"
    case "$PKG_FAMILY" in
        deb)
            if command -v apt-get >/dev/null 2>&1; then
                as_root apt-get update -qq || true
                # Reinstall and downgrade cover moving between stable and nightly.
                as_root apt-get install -y --reinstall --allow-downgrades "$pkgfile"
            else
                as_root dpkg -i "$pkgfile"
            fi
            ;;
        pacman)
            as_root pacman -U --noconfirm "$pkgfile"
            ;;
        rpm)
            if [ "$RPM_FRONTEND" = "zypper" ]; then
                as_root zypper --non-interactive --no-gpg-checks install --oldpackage --force "$pkgfile"
            else
                # "dnf install" does nothing for an equal or older version.
                local want have
                want="$(rpm -qp --qf '%{VERSION}-%{RELEASE}' "$pkgfile" 2>/dev/null)"
                have="$(rpm -q --qf '%{VERSION}-%{RELEASE}' loaf 2>/dev/null || true)"
                if [ "$have" = "$want" ]; then
                    as_root dnf reinstall -y "$pkgfile"
                else
                    as_root dnf install -y "$pkgfile" || true
                    if [ "$(rpm -q --qf '%{VERSION}-%{RELEASE}' loaf 2>/dev/null)" != "$want" ]; then
                        as_root dnf downgrade -y "$pkgfile"
                    fi
                fi
            fi
            ;;
        *)
            echo -e "${RED}Error: No native package manager configured for this distribution.${RESET}"
            return 1
            ;;
    esac
}

install_gvfs_smb() {
    echo -e "${CYAN}[*] Installing GVfs SMB support...${RESET}"
    case "$PKG_FAMILY" in
        deb)
            as_root apt-get update -qq || true
            as_root apt-get install -y gvfs gvfs-backends
            ;;
        pacman)
            as_root pacman -S --needed --noconfirm gvfs gvfs-smb
            ;;
        rpm)
            if [ "$RPM_FRONTEND" = "zypper" ]; then
                as_root zypper --non-interactive install gvfs gvfs-backend-samba
            else
                as_root dnf install -y gvfs gvfs-smb
            fi
            ;;
        *)
            echo -e "${AMBER}[!] Install GVfs and its SMB backend manually to browse SMB shares.${RESET}"
            ;;
    esac
}

install_drive_tools() {
    echo -e "${CYAN}[*] Installing drive management and formatting support...${RESET}"
    case "$PKG_FAMILY" in
        deb)
            as_root apt-get update -qq || true
            as_root apt-get install -y udisks2 libglib2.0-bin util-linux e2fsprogs dosfstools exfatprogs ntfs-3g btrfs-progs xfsprogs f2fs-tools
            ;;
        pacman)
            as_root pacman -S --needed --noconfirm udisks2 glib2 util-linux e2fsprogs dosfstools exfatprogs ntfs-3g btrfs-progs xfsprogs f2fs-tools
            ;;
        rpm)
            if [ "$RPM_FRONTEND" = "zypper" ]; then
                as_root zypper --non-interactive install udisks2 glib2 glib2-tools util-linux e2fsprogs dosfstools exfatprogs ntfs-3g btrfs-progs xfsprogs f2fs-tools
            else
                as_root dnf install -y udisks2 glib2 util-linux e2fsprogs dosfstools exfatprogs ntfs-3g btrfs-progs xfsprogs f2fs-tools
            fi
            ;;
        *)
            echo -e "${AMBER}[!] Install udisks2, glib2 (gdbus), and filesystem tools manually to format drives.${RESET}"
            ;;
    esac
}

install_desktop_entry() {
    local src="$1" name="$2"
    [ -f "$src" ] || return 0
    as_owner install -m 644 "$src" "$PREFIX/share/applications/$name"
    as_owner sed -i "s|^Exec=loaf|Exec=$PREFIX/bin/loaf|" "$PREFIX/share/applications/$name"
}

install_from_tree() {
    local tree="$1"
    install_gvfs_smb
    install_drive_tools
    echo -e "${CYAN}[*] Installing files into $PREFIX...${RESET}"
    as_owner mkdir -p "$PREFIX/bin" "$PREFIX/share/applications" "$PREFIX/share/icons/hicolor"

    as_owner install -m 755 "$tree/bin/loaf" "$PREFIX/bin/loaf"
    if [ -d "$tree/lib/loaf/qml" ]; then
        as_owner mkdir -p "$PREFIX/lib/loaf/qml"
        as_owner cp -r "$tree/lib/loaf/qml/." "$PREFIX/lib/loaf/qml/"
    fi

    install_desktop_entry "$tree/share/applications/loaf.desktop" loaf.desktop
    install_desktop_entry "$tree/share/applications/loaf-editor.desktop" loaf-editor.desktop

    # xdg-desktop-portal backend (file chooser) + D-Bus activation.
    if [ -f "$tree/share/xdg-desktop-portal/portals/loaf.portal" ]; then
        as_owner mkdir -p "$PREFIX/share/xdg-desktop-portal/portals"
        as_owner install -m 644 "$tree/share/xdg-desktop-portal/portals/loaf.portal" "$PREFIX/share/xdg-desktop-portal/portals/loaf.portal"
    fi
    if [ -f "$tree/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service" ]; then
        as_owner mkdir -p "$PREFIX/share/dbus-1/services"
        as_owner install -m 644 "$tree/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service" \
            "$PREFIX/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service"
        if [ "$PREFIX" != "/usr" ]; then
            if ! as_owner sed -i "s|^Exec=/usr/bin/loaf|Exec=$PREFIX/bin/loaf|" \
                "$PREFIX/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service" 2>/dev/null; then
                echo -e "${AMBER}[!] Warning: failed to update Exec path in $PREFIX/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service${RESET}" >&2
            fi
        fi

    fi

    if [ -d "$tree/share/icons/hicolor" ]; then
        as_owner cp -r "$tree/share/icons/hicolor/." "$PREFIX/share/icons/hicolor/" 2>/dev/null || true
    fi

    if [ -d "$tree/share/licenses/loaf" ]; then
        as_owner mkdir -p "$PREFIX/share/licenses/loaf"
        as_owner cp -r "$tree/share/licenses/loaf/." "$PREFIX/share/licenses/loaf/" 2>/dev/null || true
    fi

    if command -v update-desktop-database >/dev/null 2>&1; then
        as_owner update-desktop-database "$PREFIX/share/applications" 2>/dev/null || true
    fi
    if command -v gtk-update-icon-cache >/dev/null 2>&1; then
        as_owner gtk-update-icon-cache -f -t "$PREFIX/share/icons/hicolor" 2>/dev/null || true
    fi
}

remove_native_package() {
    echo -e "${CYAN}[*] Removing Loaf via system package manager...${RESET}"
    case "$PKG_FAMILY" in
        deb)     as_root apt-get remove -y loaf ;;
        pacman)  as_root pacman -R --noconfirm loaf ;;
        rpm)
            if [ "$RPM_FRONTEND" = "zypper" ]; then
                as_root zypper --non-interactive remove loaf
            else
                as_root dnf remove -y loaf
            fi
            ;;
    esac
}

remove_tarball_files() {
    echo -e "${CYAN}[*] Removing Loaf files from $PREFIX...${RESET}"
    as_owner rm -f "$PREFIX/bin/loaf" "$PREFIX/bin/loaf.previous"
    as_owner rm -rf "$PREFIX/lib/loaf/qml"
    as_owner rmdir "$PREFIX/lib/loaf" 2>/dev/null || true
    as_owner rm -f "$PREFIX/share/applications/loaf.desktop" "$PREFIX/share/applications/loaf-editor.desktop"
    as_owner rm -f "$PREFIX/share/xdg-desktop-portal/portals/loaf.portal"
    as_owner rm -f "$PREFIX/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service"
    as_owner rm -rf "$PREFIX/share/licenses/loaf"
    if [ -d "$PREFIX/share/icons/hicolor" ]; then
        as_owner find "$PREFIX/share/icons/hicolor" \( -name "loaf.png" -o -name "loaf.svg" \) -delete
    fi

    if command -v update-desktop-database >/dev/null 2>&1; then
        as_owner update-desktop-database "$PREFIX/share/applications" 2>/dev/null || true
    fi
}

# The AppImage carries the desktop entry and icon a menu needs.
install_appimage() {
    local image="$1"
    as_owner mkdir -p "$PREFIX/bin" "$PREFIX/share/applications" "$PREFIX/share/icons/hicolor/scalable/apps"
    as_owner install -m 755 "$image" "$PREFIX/bin/loaf"
    chmod +x "$image"
    (cd "$WORKDIR" && "$image" --appimage-extract 'usr/share/applications/*' >/dev/null 2>&1 \
        && "$image" --appimage-extract 'usr/share/icons/*' >/dev/null 2>&1) || true
    local share="$WORKDIR/squashfs-root/usr/share"
    install_desktop_entry "$share/applications/loaf.desktop" loaf.desktop
    install_desktop_entry "$share/applications/loaf-editor.desktop" loaf-editor.desktop
    if [ -f "$share/icons/hicolor/scalable/apps/loaf.svg" ]; then
        as_owner install -m 644 "$share/icons/hicolor/scalable/apps/loaf.svg" \
            "$PREFIX/share/icons/hicolor/scalable/apps/loaf.svg"
    fi
}

in_checkout() {
    [ -f "./Cargo.toml" ] && grep -q '^name = "loaf"' ./Cargo.toml
}

do_install() {
    print_banner
    detect_os
    check_nixos
    detect_arch
    detect_pkg_family
    determine_prefix "$@"

    echo -e "Platform: ${CYAN}${OS_NAME}${RESET} (${BINARY_ARCH})"
    if [ "$PKG_FAMILY" != "none" ] && [ "${FORCE_TARBALL:-0}" -ne 1 ]; then
        echo -e "Target:   ${GREEN}Native package (${PKG_FAMILY})${RESET}"
    else
        echo -e "Target:   ${CYAN}Universal tarball ($PREFIX)${RESET}"
    fi
    echo ""

    WORKDIR="$(mktemp -d)"
    trap 'rm -rf "$WORKDIR"' EXIT

    local installed=0

    # Try AppImage first if explicitly requested
    if [ "${FORCE_APPIMAGE:-0}" -eq 1 ]; then
        if download_asset "$WORKDIR" appimage; then
            install_gvfs_smb
            install_drive_tools
            install_appimage "$ASSET_FILE"
            installed=1
        else
            echo -e "${AMBER}[!] AppImage download failed; attempting fallback...${RESET}"
        fi
    fi

    # Try native package first unless forced to tarball/appimage
    if [ "$installed" -eq 0 ] && [ "${FORCE_TARBALL:-0}" -ne 1 ] && [ "${FORCE_APPIMAGE:-0}" -ne 1 ] && [ "$PKG_FAMILY" != "none" ]; then
        if download_asset "$WORKDIR" native; then
            if install_native_package "$ASSET_FILE"; then
                installed=1
            elif package_installed; then
                echo -e "${RED}Error: Could not update the installed loaf package; it was left as it is.${RESET}"
                exit 1
            else
                echo -e "${AMBER}[!] Native package installation encountered an issue. Falling back to universal tarball...${RESET}"
            fi
        else
            echo -e "${AMBER}[!] No native package asset found for $OS_NAME; using universal tarball...${RESET}"
        fi
    fi

    # Fall back to standalone tarball
    if [ "$installed" -eq 0 ]; then
        if download_asset "$WORKDIR" tarball; then
            install_from_tree "$SRC_ROOT"
            installed=1
        fi
    fi

    # Local checkout fallback
    if [ "$installed" -eq 0 ] && in_checkout; then
        if [ -f "./target/release/loaf" ]; then
            echo -e "${GREEN}[+] Installing from existing local build (./target/release/loaf)...${RESET}"
            install_from_tree "."
            installed=1
        elif command -v cargo >/dev/null 2>&1; then
            echo -e "${AMBER}[!] Building from local source with cargo...${RESET}"
            cargo build --release
            install_from_tree "."
            installed=1
        fi
    fi

    if [ "$installed" -eq 0 ]; then
        echo -e "\n${RED}Error: Could not install Loaf.${RESET}"
        echo -e "Please check your network connection or build manually from source:"
        echo -e "  git clone $GITHUB/$REPO.git && cd loaf && cargo build --release"
        exit 1
    fi

    local installed_bin="/usr/bin/loaf"
    [ -x "$installed_bin" ] && package_installed || installed_bin="$PREFIX/bin/loaf"
    if ! "$installed_bin" --version >/dev/null 2>&1; then
        echo -e "\n${RED}Error: Loaf was installed but does not start on this system.${RESET}"
        "$installed_bin" --version || true
        if [ "${FORCE_APPIMAGE:-0}" -eq 1 ]; then
            echo -e "AppImages need FUSE: install libfuse2 (or fuse2) and run ${CYAN}loaf${RESET} again."
        else
            echo -e "Its Qt or glibc is likely too old for this build. Try again with ${CYAN}--appimage${RESET}."
        fi
        exit 1
    fi

    echo -e "\n${GREEN}${BOLD}[✔] Loaf installed successfully!${RESET}"
    echo -e "Run it with: ${CYAN}loaf${RESET}"

    if [ "$PKG_FAMILY" = "none" ] || [ "${FORCE_TARBALL:-0}" -eq 1 ]; then
        if ! echo ":$PATH:" | grep -q ":$PREFIX/bin:"; then
            echo -e "${AMBER}Notice:${RESET} Add ${CYAN}$PREFIX/bin${RESET} to your PATH if it is not already included:"
            echo -e "  export PATH=\"$PREFIX/bin:\$PATH\""
        fi
    fi
}

do_update() {
    print_banner
    detect_os
    check_nixos
    detect_arch
    detect_pkg_family
    determine_prefix "$@"

    echo -e "${CYAN}[*] Checking for Loaf updates...${RESET}"
    do_install "$@"
}

do_uninstall() {
    print_banner
    detect_os
    check_nixos
    detect_arch
    detect_pkg_family
    determine_prefix "$@"

    if check_installed; then
        if package_installed; then
            remove_native_package
        fi
        if [ -f "$PREFIX/bin/loaf" ]; then
            remove_tarball_files
        fi
        echo -e "\n${GREEN}[✔] Loaf uninstalled successfully.${RESET}"
    else
        echo -e "${AMBER}Loaf does not appear to be installed on this system.${RESET}"
    fi
}

do_try() {
    print_banner
    detect_os
    check_nixos
    detect_arch
    detect_pkg_family

    echo -e "\n${CYAN}[*] Launching ephemeral test instance of Loaf...${RESET}"
    WORKDIR="$(mktemp -d)"
    trap 'rm -rf "$WORKDIR"' EXIT

    local run_bin=""
    if in_checkout && [ -f "./target/release/loaf" ]; then
        run_bin="./target/release/loaf"
    elif download_asset "$WORKDIR" tarball; then
        run_bin="$SRC_ROOT/bin/loaf"
    else
        echo -e "${RED}Error: Could not retrieve a binary to test.${RESET}"
        exit 1
    fi

    echo -e "${GREEN}[✔] Starting Loaf (Ctrl+C to quit)...${RESET}\n"
    "$run_bin"
}

show_help() {
    print_banner
    echo "Usage: curl -sSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash [options]"
    echo ""
    echo "Options:"
    echo "  (none)        Install Loaf automatically using native packages or tarball"
    echo "  --nightly     Install latest verified nightly build instead of stable release"
    echo "  --canary      Alias for --nightly"
    echo "  --appimage    Install standalone AppImage directly into \$PREFIX/bin"
    echo "  --tarball     Install universal standalone tarball directly into \$PREFIX"
    echo "  --update      Update Loaf to the latest stable version"
    echo "  --uninstall   Remove Loaf from your system"
    echo "  --try         Run Loaf temporarily without installing"
    echo "  --system      Install system-wide to /usr/local instead of ~/.local"
    echo "  --help, -h    Show this help dialog"
    echo ""
    echo "Environment Variables:"
    echo "  PREFIX        Install prefix for tarballs (default: \$HOME/.local)"
    echo "  LOAF_OS_SPOOF Override detected OS ID (for testing)"
    echo ""
}

main() {
    local action="install"
    while [ $# -gt 0 ]; do
        case "$1" in
            --try|try)
                action="try"; shift ;;
            --update|update)
                action="update"; shift ;;
            --uninstall|uninstall)
                action="uninstall"; shift ;;
            --appimage|appimage)
                FORCE_APPIMAGE=1; shift ;;
            --tarball|tarball)
                FORCE_TARBALL=1; shift ;;
            --nightly|nightly|--canary|canary)
                VERSION_TAG="nightly"; shift ;;
            --help|-h|help)
                show_help; exit 0 ;;
            --install|install)
                action="install"; shift ;;
            --system)
                SYSTEM_INSTALL=1; shift ;;
            *)
                echo -e "${RED}Unknown option: $1${RESET}"
                show_help
                exit 1
                ;;
        esac
    done

    case "$action" in
        try)       do_try "$@" ;;
        update)    do_update "$@" ;;
        uninstall) do_uninstall "$@" ;;
        install)   do_install "$@" ;;
    esac
}

main "$@"
