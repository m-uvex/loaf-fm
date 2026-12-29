{
  description = "loaf - Material 3 Expressive file manager in Rust and QML";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    let
      # QMLTermWidget 2.0 for Qt 6, the terminal widget behind the F4 panel.
      # Upstream only ships a qmake project and a Qt 5 build in nixpkgs.
      mkQmltermwidget = system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in pkgs.stdenv.mkDerivation {
          pname = "qmltermwidget-qt6";
          version = "0-unstable-2026-05-31";
          src = pkgs.fetchFromGitHub {
            owner = "Swordfish90";
            repo = "qmltermwidget";
            rev = "8913504fa2ebd220ebe7c680c32954e1b3c035c5";
            hash = "sha256-Tm4ABLH4dquCNyee8vrlWN5S5ehtZBFU2rseW6IA/dw=";
          };
          patches = [
            ./packaging/qmltermwidget/patches/0001-add-smooth-scrolling-and-text-fade.patch
            ./packaging/qmltermwidget/patches/0002-build-with-qt-6.4.patch
          ];
          nativeBuildInputs = [ pkgs.qt6.qmake ];
          buildInputs = [ pkgs.qt6.qtbase pkgs.qt6.qtdeclarative ];
          dontWrapQtApps = true;
          installPhase = ''
            runHook preInstall
            install -d $out/QMLTermWidget
            cp -r QMLTermWidget/. $out/QMLTermWidget/
            runHook postInstall
          '';
        };

      packageBuilder = system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          qmltermwidget = mkQmltermwidget system;
          qtEnv = pkgs.qt6.env "qt6-env" [
            pkgs.qt6.qtbase
            pkgs.qt6.qtdeclarative
            pkgs.qt6.qt5compat
            pkgs.qt6.qtmultimedia
            pkgs.qt6.qtsvg
            pkgs.qt6.qtwayland
          ];
        in pkgs.rustPlatform.buildRustPackage {
          pname = "loaf";
          version = "0.6.0";
          src = ./.;
          cargoLock = {
            lockFile = ./Cargo.lock;
          };
          nativeBuildInputs = with pkgs; [
            pkg-config
            cmake
            ninja
            mold
            qt6.qttools
            qt6.wrapQtAppsHook
          ];
          RUSTFLAGS = "-C link-arg=-fuse-ld=mold";
          qtWrapperArgs = [
            "--prefix PATH : ${
              pkgs.lib.makeBinPath (with pkgs; [
                glib
                udisks2
                util-linux
                e2fsprogs
                dosfstools
                exfatprogs
                ntfs3g
                btrfs-progs
                xfsprogs
                f2fs-tools
              ])
            }"
          ];
          dontUseCmakeConfigure = true;
          dontUseNinjaBuild = true;
          dontUseNinjaInstall = true;
          buildInputs = [
            qtEnv
            pkgs.libGL
            pkgs.p7zip
            pkgs.zip
            pkgs.shared-mime-info
            qmltermwidget
          ];
          QMAKE = "${qtEnv}/bin/qmake";
          postPatch = ''
            export QMAKE="${qtEnv}/bin/qmake"
          '';
          QT_PLUGIN_PATH = "${qtEnv}/lib/qt-6/plugins";
          QML2_IMPORT_PATH = "${qtEnv}/lib/qt-6/qml";
          LD_LIBRARY_PATH = "${pkgs.lib.makeLibraryPath [ qtEnv pkgs.libGL ]}";
          XDG_DATA_DIRS = "${pkgs.shared-mime-info}/share";
          postInstall = ''
            install -Dm644 packaging/assets/loaf.desktop $out/share/applications/loaf.desktop
            install -Dm644 packaging/assets/loaf-editor.desktop $out/share/applications/loaf-editor.desktop
            install -Dm644 packaging/assets/loaf.portal $out/share/xdg-desktop-portal/portals/loaf.portal
            install -Dm644 packaging/assets/org.freedesktop.impl.portal.desktop.loaf.service $out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service
            substituteInPlace $out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.loaf.service \
              --replace-fail "Exec=/usr/bin/loaf" "Exec=$out/bin/loaf"
            mkdir -p $out/share/icons
            cp -r packaging/assets/icons/hicolor $out/share/icons/
            install -d $out/lib/loaf/qml
            cp -r ${qmltermwidget}/QMLTermWidget $out/lib/loaf/qml/
          '';
        };
    in
    (flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        qmltermwidget = mkQmltermwidget system;
        qtEnv = pkgs.qt6.env "qt6-env" [
          pkgs.qt6.qtbase
          pkgs.qt6.qtdeclarative
          pkgs.qt6.qt5compat
          pkgs.qt6.qtmultimedia
          pkgs.qt6.qtsvg
          pkgs.qt6.qtwayland
        ];
      in {
        packages.default = packageBuilder system;
        packages.qmltermwidget = qmltermwidget;

        apps.default = {
          type = "app";
          program = "${self.packages.${system}.default}/bin/loaf";
        };

        devShells.default = pkgs.mkShell {
          nativeBuildInputs = with pkgs; [
            pkg-config
            cmake
            ninja
            mold
            rustc
            cargo
            rustfmt
            clippy
            patchelf
            qt6.qttools
          ];

          buildInputs = [
            qtEnv
            pkgs.libGL
            pkgs.p7zip
            pkgs.zip
            pkgs.shared-mime-info
            qmltermwidget
          ];

          QMAKE = "${qtEnv}/bin/qmake";
          shellHook = ''
            # qtbase's setup-hook exports QMAKE=<qtbase>/bin/qmake, which lacks
            # modules like Qml (no libQt6Qml.prl). qt-build-utils runs qmake with
            # env cleared, dropping QMAKEPATH, so point QMAKE at the qt6-env
            # wrapper whose compiled-in prefix contains all modules.
            export QMAKE="${qtEnv}/bin/qmake"
            case " ''${RUSTFLAGS:-} " in
              *-fuse-ld*) ;;
              *) export RUSTFLAGS="''${RUSTFLAGS:+$RUSTFLAGS }-C link-arg=-fuse-ld=mold" ;;
            esac
          '';
          QT_PLUGIN_PATH = "${qtEnv}/lib/qt-6/plugins";
          QML2_IMPORT_PATH = "${qmltermwidget}:${qtEnv}/lib/qt-6/qml";
          LD_LIBRARY_PATH = "${pkgs.lib.makeLibraryPath [ qtEnv pkgs.libGL ]}:$LD_LIBRARY_PATH";
          LIBRARY_PATH = "${pkgs.lib.makeLibraryPath [ qtEnv pkgs.libGL ]}:$LIBRARY_PATH";
          XDG_DATA_DIRS = "${pkgs.shared-mime-info}/share:$XDG_DATA_DIRS";
        };
      })
    ) // {
      overlays.default = final: prev: {
        loaf = packageBuilder final.system;
      };
    };
}