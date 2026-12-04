{
  description = "loaf - Material 3 Expressive file manager in C++26, Qt 6.12, QML, and GLSL";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    let
      packageBuilder = system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          qtEnv = pkgs.qt6.env "qt6-env" [
            pkgs.qt6.qtbase
            pkgs.qt6.qtdeclarative
            pkgs.qt6.qtshadertools
            pkgs.qt6.qtsvg
            pkgs.qt6.qtwayland
          ];
        in pkgs.gcc16Stdenv.mkDerivation {
          pname = "loaf";
          version = "0.6.0";
          src = ./.;

          nativeBuildInputs = with pkgs; [
            cmake
            ninja
            mold
            pkg-config
            qt6.qttools
            qt6.qtshadertools
            qt6.wrapQtAppsHook
          ];

          buildInputs = [
            qtEnv
            pkgs.libGL
            pkgs.qrencode
            pkgs.p7zip
            pkgs.zip
            pkgs.shared-mime-info
          ];

          cmakeFlags = [
            "-DLOAF_PRODUCTION=ON"
            "-DLOAF_ENABLE_TESTS=OFF"
          ];
        };
    in
    (flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        qtEnv = pkgs.qt6.env "qt6-env" [
          pkgs.qt6.qtbase
          pkgs.qt6.qtdeclarative
          pkgs.qt6.qtshadertools
          pkgs.qt6.qtsvg
          pkgs.qt6.qtwayland
        ];
      in {
        packages.default = packageBuilder system;

        apps.default = {
          type = "app";
          program = "${self.packages.${system}.default}/bin/loaf";
        };

        devShells.default = (pkgs.mkShell.override { stdenv = pkgs.gcc16Stdenv; }) {
          nativeBuildInputs = with pkgs; [
            cmake
            ninja
            pkg-config
            mold
            ccache
            clang-tools
            patchelf
            qt6.qttools
            qt6.qtshadertools
          ];

          buildInputs = [
            qtEnv
            pkgs.libGL
            pkgs.qrencode
            pkgs.p7zip
            pkgs.zip
            pkgs.shared-mime-info
          ];

          QMAKE = "${qtEnv}/bin/qmake";
          shellHook = ''
            export QMAKE="${qtEnv}/bin/qmake"
          '';
          QT_PLUGIN_PATH = "${qtEnv}/lib/qt-6/plugins";
          QML2_IMPORT_PATH = "${qtEnv}/lib/qt-6/qml";
          LD_LIBRARY_PATH = "${pkgs.lib.makeLibraryPath [ qtEnv pkgs.libGL pkgs.qrencode ]}:$LD_LIBRARY_PATH";
          LIBRARY_PATH = "${pkgs.lib.makeLibraryPath [ qtEnv pkgs.libGL pkgs.qrencode ]}:$LIBRARY_PATH";
          XDG_DATA_DIRS = "${pkgs.shared-mime-info}/share:$XDG_DATA_DIRS";
        };
      })
    ) // {
      overlays.default = final: prev: {
        loaf = packageBuilder final.system;
      };
    };
}
