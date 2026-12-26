# Allmend's Nix packages: the `allmend` CLI, the sync server and the Tauri desktop app.
#
# One Rust toolchain for all three: rust-toolchain.toml via rust-overlay (it carries the
# wasm32 target the desktop app's web build needs).
{ pkgs, rust }:

let
  inherit (pkgs) lib stdenv;

  rustPlatform = pkgs.makeRustPlatform {
    cargo = rust;
    rustc = rust;
  };

  cargoToml = builtins.fromTOML (builtins.readFile ../app/src-tauri/Cargo.toml);
  version = cargoToml.package.version;

  # Only what git tracks, minus things no build reads.
  src = lib.fileset.toSource {
    root = ./..;
    fileset = lib.fileset.difference (lib.fileset.gitTracked ./..) (
      lib.fileset.unions [
        ../flake.nix
        ../flake.lock
        ../nix
        ../docs
        ../deploy
        ../.github
        ../.claude
        ../.agents
      ]
    );
  };

  meta = {
    homepage = "https://allmend.app";
    license = lib.licenses.agpl3Plus;
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };

  cargoLock.lockFile = ../Cargo.lock;

  # A single Rust crate's binary, built from the workspace.
  workspaceBin =
    { pname, crate, description }:
    rustPlatform.buildRustPackage {
      inherit pname version src cargoLock;
      cargoBuildFlags = [ "-p" crate ];
      # The workspace's tests need fixtures, Node and a display; `make check` runs them.
      doCheck = false;
      nativeBuildInputs = [ pkgs.pkg-config ];
      buildInputs = [ pkgs.openssl pkgs.aws-lc pkgs.sqlite ];
      meta = meta // {
        inherit description;
        mainProgram = pname;
      };
    };

  allmend = workspaceBin {
    pname = "allmend";
    crate = "vault-cli";
    description = "Allmend's command line: notes and tasks in a markdown vault, for you and your agents";
  };

  allmend-server = workspaceBin {
    pname = "allmend-server";
    crate = "allmend-server";
    description = "Sync server for Allmend's markdown task and note vaults";
  };

  # Tauri's Linux system libraries (the apt list in .github/workflows/check.yml).
  tauriLibs =
    with pkgs;
    lib.optionals stdenv.hostPlatform.isLinux [
      webkitgtk_4_1
      gtk3
      glib
      glib-networking
      libsoup_3
      librsvg
      libayatana-appindicator
      xdotool
      openssl
      aws-lc # aws-lc-sys (rustls): nixpkgs' cargo setup hook sets AWS_LC_SYS_USE_SYSTEM=1
      dbus
    ];

  # The app's and the web core's npm lockfiles (Makefile APP_DEPS, WASM_JS_DEPS).
  appNpmDeps = pkgs.fetchNpmDeps {
    name = "allmend-app-npm-deps";
    src = "${src}/app";
    hash = "sha256-wqGiOdWDb6hb0bV4vfaEkIpSrqkenUr6up0+UGViEKM=";
  };
  wasmJsNpmDeps = pkgs.fetchNpmDeps {
    name = "allmend-wasm-js-npm-deps";
    src = "${src}/crates/vault-wasm/js";
    hash = "sha256-KVV4BjfX62pl4cIIktArbyExeXqxhwYo5bOm9mGZwz8=";
  };

  # The web build's WebAssembly core and pdf module (`make wasm`); shared by the desktop app's and
  # the web app's builds.
  buildWasm = ''
    cp -r ${wasmJsNpmDeps} "$TMPDIR/wasm-js-npm-cache"
    chmod -R u+w "$TMPDIR/wasm-js-npm-cache"
    (cd crates/vault-wasm/js && npm ci --offline --ignore-scripts --cache "$TMPDIR/wasm-js-npm-cache")

    cargo build -p vault-wasm -p pdf-wasm --profile wasm-release \
      --target wasm32-unknown-unknown --offline -j "$NIX_BUILD_CORES"
    out_dir=target/wasm32-unknown-unknown/wasm-release
    wasm-bindgen --target web --out-dir crates/vault-wasm/pkg "$out_dir/vault_wasm.wasm"
    wasm-bindgen --target web --out-dir crates/pdf-wasm/pkg "$out_dir/pdf_wasm.wasm"
  '';

  # The web app (app/ built for the browser: `npm run build`, its dist/), for allmend-server's
  # `[web] dir` to serve at / (R-3.8.19). A Rust package only for cargo's vendored crates, which
  # the WebAssembly build needs.
  allmend-web = rustPlatform.buildRustPackage {
    pname = "allmend-web";
    inherit version src cargoLock;

    npmDeps = appNpmDeps;
    npmRoot = "app";

    nativeBuildInputs = with pkgs; [
      nodejs_26
      npmHooks.npmConfigHook
      wasm-bindgen-cli_0_2_130 # must match the =0.2.130 pin in Cargo.toml
    ];

    buildPhase = ''
      runHook preBuild
      ${buildWasm}
      (cd app && npm run build)
      runHook postBuild
    '';
    doCheck = false;
    installPhase = ''
      runHook preInstall
      cp -r app/dist "$out"
      test -f "$out/index.html"
      runHook postInstall
    '';

    meta = meta // {
      description = "Allmend's web app, for allmend-server to serve";
      platforms = lib.platforms.all;
    };
  };

  allmend-app = rustPlatform.buildRustPackage {
    pname = "allmend-app";
    inherit version src cargoLock;

    npmDeps = appNpmDeps;
    npmRoot = "app";
    buildAndTestSubdir = "app/src-tauri";
    # The bundle config, as the release bundles use it (tauri.bundle.json): the `allmend` CLI
    # as the app's sidecar (which the app copies to ~/.local/share/allmend/bin for agents) and
    # the third-party notices. Its beforeBuildCommand's `scripts/sidecar.ts` step is replaced
    # by copying in the `allmend` package (preBuild), so the CLI isn't compiled twice.
    tauriBuildFlags = [
      "--config"
      "tauri.bundle.json"
      "--config"
      "tauri.nix.json" # written in preBuild
    ];

    nativeBuildInputs =
      with pkgs;
      [
        cargo-tauri.hook
        nodejs_26
        npmHooks.npmConfigHook
        wasm-bindgen-cli_0_2_130 # must match the =0.2.130 pin in Cargo.toml
        cargo-about
        pkg-config
      ]
      ++ lib.optionals stdenv.hostPlatform.isLinux [ wrapGAppsHook3 ];

    buildInputs = tauriLibs ++ lib.optionals (!stdenv.hostPlatform.isLinux) [ pkgs.aws-lc ];

    # The web build imports the WebAssembly core (`make wasm`), which the app's `npm run build`
    # (Tauri's beforeBuildCommand) doesn't build itself.
    preBuild = ''
      ${buildWasm}

      # The sidecar, where `bundle.externalBin: ["binaries/allmend"]` expects it.
      install -Dm755 ${allmend}/bin/allmend \
        app/src-tauri/binaries/allmend-${stdenv.hostPlatform.rust.rustcTarget}
      cat > app/src-tauri/tauri.nix.json <<'JSON'
      ${builtins.toJSON { build.beforeBuildCommand = "npm run build && node scripts/notices.ts"; }}
      JSON
    '';

    doCheck = false;

    # Wrap only the app: the `allmend` sidecar beside it is copied to
    # ~/.local/share/allmend/bin for agents, and must stay the real binary, not a wrapper script.
    dontWrapGApps = true;
    postFixup = lib.optionalString stdenv.hostPlatform.isLinux ''
      # ALLMEND_LAUNCH_PATH: see postPatch. WEBKIT_DISABLE_DMABUF_RENDERER: WebKitGTK's DMA-BUF
      # renderer misbehaves on some GPUs/compositors.
      wrapGApp "$out/bin/allmend-app" \
        --set ALLMEND_LAUNCH_PATH "$out/bin/allmend-app" \
        --set-default WEBKIT_DISABLE_DMABUF_RENDERER 1
    '';

    # The app writes its own path beside the agents' CLI copy (allmend-app.path) so
    # `allmend add --gui` can start it; that must be the wrapper above, not the wrapped binary
    # `current_exe()` returns. Upstream only overrides it for an AppImage ($APPIMAGE).
    postPatch = ''
      substituteInPlace app/src-tauri/src/cli_copy.rs \
        --replace-fail 'let appimage = std::env::var_os("APPIMAGE").map(PathBuf::from);' \
          'let appimage = std::env::var_os("ALLMEND_LAUNCH_PATH").or_else(|| std::env::var_os("APPIMAGE")).map(PathBuf::from);'
    '';

    meta = meta // {
      description = "A shared workspace for you and your agents: notes and tasks as plain markdown files";
      mainProgram = "allmend-app";
    };
  };
in
{
  inherit allmend allmend-server allmend-app allmend-web;
}
