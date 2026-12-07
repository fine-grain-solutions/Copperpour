{
  description = "Development environment for Copperpour";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    self,
    nixpkgs,
    rust-overlay,
    ...
  }: let
    supportedSystems = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
    pkgsFor = system:
      import nixpkgs {
        inherit system;
        overlays = [(import rust-overlay)];
      };
  in {
    packages = forAllSystems (
      system: let
        pkgs = pkgsFor system;
        rustToolchain = pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;
        rustPlatform = pkgs.makeRustPlatform {
          cargo = rustToolchain;
          rustc = rustToolchain;
        };
        version = (builtins.fromTOML (builtins.readFile ./Cargo.toml)).workspace.package.version;
      in rec {
        copperpour = rustPlatform.buildRustPackage {
          pname = "copperpour";
          inherit version;

          src = pkgs.lib.cleanSourceWith {
            src = ./.;
            filter = path: type:
              pkgs.lib.cleanSourceFilter path type
              && !(type == "directory" && builtins.baseNameOf path == "target");
          };

          cargoLock.lockFile = ./Cargo.lock;

          nativeBuildInputs = with pkgs; [
            cmake
            protobuf
            pkg-config
            makeWrapper
          ];

          PROTOC = "${pkgs.protobuf}/bin/protoc";
          PROTOC_INCLUDE = "${pkgs.protobuf}/include";

          # Since NixOS/nixpkgs#537108, cargoSetupHook forces -sys crates onto
          # system libraries (aws-lc-sys, libsqlite3-sys, ...). Opt out of all
          # of it, so the vendored C libraries match the release builds
          # (Copperpour/Copperpour#494).
          dontCargoUseSystemLibs = true;

          cargoBuildFlags = [
            "-p"
            "copperpour"
            "--bin"
            "copperpour"
          ];

          cargoTestFlags = [
            "-p"
            "copperpour"
            "--lib"
            "--tests"
          ];

          # Protocol tests spawn the packaged server. Give that child an
          # explicit writable state directory instead of Nix's read-only
          # sandbox home.
          preCheck = ''
            export COPPERPOUR_STATE_DIR="$TMPDIR/copperpour-state"
            mkdir -p "$COPPERPOUR_STATE_DIR"
          '';

          # The stock KiCad library tables resolve through these variables.
          # NixOS sets them only inside KiCad's own wrapper, so a server
          # launched by an MCP client would otherwise see no stock symbols or
          # footprints. Prefer the libraries of the kicad-cli on PATH, so the
          # server embeds the same symbol versions that the user's KiCad and
          # kicad-cli ERC compare against; fall back to this flake's libraries.
          # Values the caller already set always win.
          postInstall = ''
            wrapProgram $out/bin/copperpour \
              --run 'if [ -z "''${KICAD10_SYMBOL_DIR:-}''${KICAD10_FOOTPRINT_DIR:-}" ] && kc=$(command -v kicad-cli 2>/dev/null); then eval "$(grep -E "^export KICAD10_(SYMBOL|FOOTPRINT)_DIR=" "$(readlink -f "$kc")" 2>/dev/null)"; fi' \
              --set-default KICAD10_SYMBOL_DIR "${pkgs.kicad.libraries.symbols}/share/kicad/symbols" \
              --set-default KICAD10_FOOTPRINT_DIR "${pkgs.kicad.libraries.footprints}/share/kicad/footprints" \
              --run 'export KICAD9_SYMBOL_DIR="''${KICAD9_SYMBOL_DIR:-$KICAD10_SYMBOL_DIR}"' \
              --run 'export KICAD9_FOOTPRINT_DIR="''${KICAD9_FOOTPRINT_DIR:-$KICAD10_FOOTPRINT_DIR}"' \
              --run 'export KICAD10_3RD_PARTY="''${KICAD10_3RD_PARTY:-$HOME/.local/share/kicad/10.0/3rdparty}"'
          '';

          meta.mainProgram = "copperpour";
        };

        default = copperpour;
      }
    );

    apps = forAllSystems (system: {
      copperpour = {
        type = "app";
        program = "${self.packages.${system}.copperpour}/bin/copperpour";
      };
      default = self.apps.${system}.copperpour;
    });

    devShells = forAllSystems (
      system: let
        pkgs = pkgsFor system;
        rustToolchain = pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;
        python = pkgs.python3.withPackages (pythonPackages: [pythonPackages.jsonschema]);
      in {
        default = pkgs.mkShell {
          packages = with pkgs; [
            rustToolchain
            protobuf
            cmake
            pkg-config
            file
            kicad-small
            python
            zip
          ];

          # copperpour-ipc/build.rs can discover these from PATH, but setting
          # them explicitly also makes protobuf's well-known types reliable
          # with Nix store paths.
          PROTOC = "${pkgs.protobuf}/bin/protoc";
          PROTOC_INCLUDE = "${pkgs.protobuf}/include";

          # The ignored real-KiCad integration test needs both kicad-cli and
          # the stock Device library, even on an otherwise clean machine.
          KICAD10_SYMBOL_DIR = "${pkgs.kicad.libraries.symbols}/share/kicad/symbols";
        };
      }
    );
  };
}
