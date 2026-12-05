{
    description = "loaf - Material 3 Expressive file manager for NixOS in C++26, Qt 6.12, QML, and GLSL";

    inputs = {
        nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
        flake-utils.url = "github:numtide/flake-utils";
    };

    outputs = {
        self,
        nixpkgs,
        flake-utils,
    }: let
        supportedSystems = ["x86_64-linux" "aarch64-linux"];
    in
        (
            flake-utils.lib.eachSystem supportedSystems (system: let
                pkgs = nixpkgs.legacyPackages.${system};
                loaf = pkgs.callPackage ./nix/default.nix {src = self;};
            in {
                packages.default = loaf;

                apps.default = {
                    type = "app";
                    program = "${loaf}/bin/loaf";
                };

                checks = {
                    package = loaf;
                    unit-tests = loaf.passthru.unitTests;
                };

                devShells.default = pkgs.callPackage ./nix/shell.nix {};
            })
        )
        // {
            overlays.default = final: prev: {
                loaf = final.callPackage ./nix/default.nix {src = self;};
            };
        };
}
