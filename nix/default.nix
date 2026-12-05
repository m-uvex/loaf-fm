{
    lib,
    gcc16Stdenv,
    cmake,
    ninja,
    mold,
    pkg-config,
    clang-tools,
    qt6,
    libGL,
    qrencode,
    ffmpeg,
    mupdf,
    libpng,
    shared-mime-info,
    p7zip,
    zip,
    util-linux,
    glib,
    libsecret,
    src ? lib.cleanSource ../.,
    version ? "0.6.0",
}: let
    qtEnv = qt6.env "qt6-env" [
        qt6.qtbase
        qt6.qtdeclarative
        qt6.qtimageformats
        qt6.qtshadertools
        qt6.qtsvg
        qt6.qtwayland
    ];

    runtimeBins = [
        p7zip
        zip
        util-linux
        glib.bin
        libsecret
    ];

    unitTests = gcc16Stdenv.mkDerivation {
        pname = "loaf-tests";
        inherit version src;

        nativeBuildInputs = [
            cmake
            ninja
            mold
            pkg-config
            clang-tools
            qt6.qttools
            qt6.qtshadertools
        ];

        buildInputs = [
            qtEnv
            libGL
            qrencode
            ffmpeg
            mupdf
            libpng
            p7zip
            zip
            shared-mime-info
        ];

        cmakeFlags = [
            "-DCMAKE_BUILD_TYPE=Debug"
            "-DLOAF_ENABLE_TESTS=ON"
            "-DLOAF_ENABLE_WERROR=ON"
            "-DLOAF_CONTRACTS=enforce"
        ];

        buildPhase = ''
            runHook preBuild
            ninja loaf_tests format_check qml_format_check
            runHook postBuild
        '';

        doCheck = true;
        checkPhase = ''
            runHook preCheck
            export HOME="$(mktemp -d)"
            export XDG_CONFIG_HOME="$HOME/.config"
            export XDG_DATA_HOME="$HOME/.local/share"
            export XDG_CACHE_HOME="$HOME/.cache"
            export QT_QPA_PLATFORM=offscreen
            export QT_QUICK_CONTROLS_STYLE=Basic
            export QT_FORCE_STDERR_LOGGING=1
            ctest --output-on-failure
            runHook postCheck
        '';

        installPhase = ''
            mkdir -p "$out"
            touch "$out/passed"
        '';
    };
in
    gcc16Stdenv.mkDerivation {
        pname = "loaf";
        inherit version src;

        nativeBuildInputs = [
            cmake
            ninja
            mold
            pkg-config
            qt6.qttools
            qt6.qtshadertools
            qt6.wrapQtAppsHook
        ];

        buildInputs =
            [
                qtEnv
                libGL
                qrencode
                ffmpeg
                mupdf
                libpng
                shared-mime-info
            ]
            ++ runtimeBins;

        cmakeFlags = [
            "-DLOAF_PRODUCTION=ON"
            "-DLOAF_ENABLE_TESTS=OFF"
        ];

        qtWrapperArgs = [
            "--prefix"
            "PATH"
            ":"
            (lib.makeBinPath runtimeBins)
            "--prefix"
            "XDG_DATA_DIRS"
            ":"
            "${shared-mime-info}/share"
        ];

        passthru = {
            inherit qtEnv unitTests;
        };

        meta = {
            description = "Material 3 Expressive file manager for NixOS in C++26, Qt 6.12, QML, and GLSL";
            homepage = "https://github.com/m-uvex/loaf-fm";
            # Loaf's original source is MIT; compiled binaries link MuPDF (AGPL-3.0+) and system FFmpeg (GPL-3.0+).
            license = lib.licenses.agpl3Plus;
            platforms = ["x86_64-linux" "aarch64-linux"];
            mainProgram = "loaf";
        };
    }
