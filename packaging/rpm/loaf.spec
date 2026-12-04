# RPM spec for Loaf (Fedora / RHEL / openSUSE-compatible).
#
# Build from a source tarball:
#   git archive --prefix=loaf-0.6.0/ -o ~/rpmbuild/SOURCES/loaf-0.6.0.tar.gz HEAD
#   rpmbuild -ba packaging/rpm/loaf.spec
#
# Or package an already built binary (build/production/loaf) without
# compiling again:
#   rpmbuild -bb --define "_prebuilt 1" --define "_sourcedir $PWD" packaging/rpm/loaf.spec

%global debug_package %{nil}
%define _prefix /usr

Name:           loaf
Version:        0.6.0
Release:        1%{?dist}
Summary:        Material 3 Expressive file manager built with C++26, Qt 6.12, QML, and GLSL
License:        MIT
URL:            https://github.com/m-uvex/loaf-fm
Source0:        %{name}-%{version}.tar.gz

%if 0%{!?_prebuilt:1}
BuildRequires:  gcc-c++ >= 16
BuildRequires:  cmake >= 3.28
BuildRequires:  ninja-build
BuildRequires:  pkgconfig
BuildRequires:  qrencode-devel
BuildRequires:  qt6-qtbase-devel >= 6.12
BuildRequires:  qt6-qtdeclarative-devel >= 6.12
BuildRequires:  qt6-qtshadertools-devel >= 6.12
BuildRequires:  qt6-qtsvg-devel >= 6.12
BuildRequires:  qt6-qttools-devel >= 6.12
%endif
BuildRequires:  desktop-file-utils

Requires:       qrencode-libs
Requires:       qt6-qtbase-gui >= 6.12
Requires:       qt6-qtdeclarative >= 6.12
Requires:       qt6-qtsvg >= 6.12
Requires:       hicolor-icon-theme
Requires:       gvfs
%if 0%{?suse_version}
Requires:       gvfs-backend-samba
%else
Requires:       gvfs-smb
%endif
Recommends:     qt6-qtwayland
Recommends:     (7zip or p7zip)
Recommends:     tar
Recommends:     zstd
Recommends:     udisks2
Recommends:     ffmpegthumbnailer
Suggests:       evince-thumbnailer
Recommends:     xdg-utils
Recommends:     libsecret
Suggests:       polkit

%description
Loaf is a fast file manager for Linux with a Material 3 Expressive design
built with C++26, Qt 6.12 Quick/QML, and GLSL shaders: tabs and split view,
background file operations with progress and undo, freedesktop trash,
archive browsing and extraction, shared thumbnails, GTK bookmarks, Recent
and Starred files, and a low-power mode for older computers.

%prep
%if 0%{?_prebuilt:1}
%setup -q -c -T -n %{name}-%{version}
cp -a "%{_sourcedir}/packaging" "%{_sourcedir}/README.md" "%{_sourcedir}/LICENSE" "%{_sourcedir}/THIRD-PARTY-LICENSES.md" .
install -Dm755 "%{_sourcedir}/build/production/loaf" build/production/loaf
%else
%autosetup -n %{name}-%{version}
%endif

%build
%if 0%{!?_prebuilt:1}
cmake --preset production -DCMAKE_INSTALL_PREFIX=%{_prefix}
cmake --build --preset production
%endif

%install
install -Dm755 build/production/loaf %{buildroot}%{_bindir}/loaf
install -Dm644 packaging/assets/loaf.desktop %{buildroot}%{_datadir}/applications/loaf.desktop
install -Dm644 packaging/assets/loaf.portal %{buildroot}%{_datadir}/xdg-desktop-portal/portals/loaf.portal
install -Dm644 packaging/assets/org.freedesktop.impl.portal.desktop.loaf.service %{buildroot}%{_datadir}/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service
for sz in 16 32 48 64 128 256 512; do
    install -Dm644 packaging/assets/icons/hicolor/${sz}x${sz}/apps/loaf.png \
        %{buildroot}%{_datadir}/icons/hicolor/${sz}x${sz}/apps/loaf.png
done
install -Dm644 packaging/assets/icons/hicolor/scalable/apps/loaf.svg \
    %{buildroot}%{_datadir}/icons/hicolor/scalable/apps/loaf.svg
install -Dm644 LICENSE %{buildroot}%{_datadir}/licenses/%{name}/LICENSE
install -Dm644 THIRD-PARTY-LICENSES.md %{buildroot}%{_datadir}/licenses/%{name}/THIRD-PARTY-LICENSES.md

%check
desktop-file-validate %{buildroot}%{_datadir}/applications/loaf.desktop

%files
%license LICENSE
%doc README.md THIRD-PARTY-LICENSES.md
%{_bindir}/loaf
%{_datadir}/applications/loaf.desktop
%{_datadir}/xdg-desktop-portal/portals/loaf.portal
%{_datadir}/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service
%{_datadir}/icons/hicolor/*/apps/loaf.*
%{_datadir}/licenses/%{name}/

%changelog
* Fri Dec 05 2026 Loaf contributors - 0.6.0-1
- Pure C++26 / Qt 6.12 / QML / GLSL native rewrite; removed Rust, Cargo, cxx-qt, and Qt5Compat.
