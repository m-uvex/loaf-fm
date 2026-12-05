{
    lib,
    mkShell,
    gcc16Stdenv,
    cmake,
    ninja,
    pkg-config,
    mold,
    ccache,
    clang-tools,
    qt6,
    libGL,
    qrencode,
    ffmpeg,
    mupdf,
    libpng,
    p7zip,
    zip,
    util-linux,
    glib,
    libsecret,
    shared-mime-info,
}: let
    qtEnv = qt6.env "qt6-env" [
        qt6.qtbase
        qt6.qtdeclarative
        qt6.qtimageformats
        qt6.qtshadertools
        qt6.qtsvg
        qt6.qtwayland
    ];

    libPath = lib.makeLibraryPath [
        qtEnv
        libGL
        qrencode
        (lib.getLib ffmpeg)
        (lib.getLib mupdf)
        (lib.getLib libpng)
    ];
in
    (mkShell.override {stdenv = gcc16Stdenv;}) {
        nativeBuildInputs = [
            cmake
            ninja
            pkg-config
            mold
            ccache
            clang-tools
            qt6.qttools
            qt6.qtshadertools
        ];

        buildInputs = [
            qtEnv
            libGL
            qrencode
            (lib.getDev ffmpeg)
            (lib.getLib ffmpeg)
            (lib.getDev mupdf)
            (lib.getLib mupdf)
            libpng
            p7zip
            zip
            util-linux
            glib.bin
            libsecret
            shared-mime-info
        ];

        QMAKE = "${qtEnv}/bin/qmake";
        shellHook = ''
            export QMAKE="${qtEnv}/bin/qmake"
        '';
        QT_PLUGIN_PATH = "${qtEnv}/lib/qt-6/plugins";
        QML2_IMPORT_PATH = "${qtEnv}/lib/qt-6/qml";
        LD_LIBRARY_PATH = "${libPath}:$LD_LIBRARY_PATH";
        LIBRARY_PATH = "${libPath}:$LIBRARY_PATH";
        XDG_DATA_DIRS = "${shared-mime-info}/share:$XDG_DATA_DIRS";
    }
