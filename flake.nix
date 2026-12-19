{
  description = "Allmend - a shared workspace for you and your agents (Rust + Tauri + React)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, rust-overlay }@inputs:
    {
      # services.allmend-server: the sync server (remote MCP at /mcp) with a local SeaweedFS.
      nixosModules.default = import ./nix/module.nix { inherit (self) packages; inherit inputs; };
    }
    // flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ rust-overlay.overlays.default ];
        };
        inherit (pkgs) lib stdenv;

        # Channel, components and targets come straight from rust-toolchain.toml.
        rust = pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;

        # Tauri's Linux system libraries (the apt list in .github/workflows/check.yml).
        tauriLibs = with pkgs; lib.optionals stdenv.hostPlatform.isLinux [
          webkitgtk_4_1
          gtk3
          glib
          glib-networking
          cairo
          pango
          gdk-pixbuf
          atk
          libsoup_3
          librsvg
          libayatana-appindicator
          xdotool # libxdo
          openssl
          dbus
        ];
        allmendPkgs = import ./nix/packages.nix { inherit pkgs rust; };
      in
      {
        packages = allmendPkgs // {
          default = allmendPkgs.allmend-app;
        };

        apps.default = flake-utils.lib.mkApp { drv = allmendPkgs.allmend-app; };

        checks = nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          allmend-server = import ./nix/test.nix {
            inherit pkgs;
            module = self.nixosModules.default;
          };
        };

        devShells.default = pkgs.mkShell {
          nativeBuildInputs = with pkgs; [
            pkg-config
            rust
            nodejs_26
            uv
            # Pinned tools from mise.toml.
            cargo-deny
            cargo-llvm-cov
            cargo-about
            wasm-bindgen-cli_0_2_130 # must match the =0.2.130 pin in Cargo.toml
            gnumake
            git
          ] ++ lib.optionals stdenv.hostPlatform.isLinux [
            # Desktop e2e (make app-e2e-desktop): tauri-driver drives WebKitWebDriver under Xvfb.
            webkitgtk_4_1 # provides WebKitWebDriver
            xvfb-run
            file
          ];

          buildInputs = tauriLibs;

          shellHook = ''
            # The Makefile's `tools` gate (scripts/setup.sh --ensure) insists on mise; this shell
            # already provides every tool it checks for, so skip it the way `make setup` does.
            export ALLMEND_SETUP=1
          '' + lib.optionalString stdenv.hostPlatform.isLinux ''
            export GIO_MODULE_DIR="${pkgs.glib-networking}/lib/gio/modules/"
            export XDG_DATA_DIRS="${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}:${pkgs.gtk3}/share/gsettings-schemas/${pkgs.gtk3.name}:$XDG_DATA_DIRS"
            export LD_LIBRARY_PATH="${lib.makeLibraryPath tauriLibs}:$LD_LIBRARY_PATH"
            # WebKitGTK's DMA-BUF renderer misbehaves on some GPUs/compositors.
            export WEBKIT_DISABLE_DMABUF_RENDERER=1
          '';
        };

        formatter = pkgs.nixfmt;
      });
}
