# NixOS module: allmend-server (the sync server, remote MCP at /mcp) and, by default, a local
# SeaweedFS as its S3-compatible vault store, as deploy/compose.yml runs them.
#
# Secrets: `credentialsFile` is an environment file with S3_ACCESS_KEY and S3_SECRET_KEY. It is
# read through systemd credentials at start and never enters the Nix store: the server's TOML
# and SeaweedFS's S3 identities are written to /run at start.
#
# Put a TLS reverse proxy in front and set `publicUrl` to its https:// address
# (deploy/README.md). The server listens on loopback by default.
flake:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.allmend-server;
  sw = cfg.seaweedfs;
  inherit (lib)
    mkEnableOption
    mkOption
    mkIf
    types
    ;
  system = pkgs.stdenv.hostPlatform.system;

  toml = pkgs.formats.toml { };

  # Placeholders the start script swaps for the secrets (replace-secret, never sed).
  accessKeyPlaceholder = "@ALLMEND_S3_ACCESS_KEY@";
  secretKeyPlaceholder = "@ALLMEND_S3_SECRET_KEY@";

  serverSettings = lib.recursiveUpdate {
    listen = "${cfg.listenAddress}:${toString cfg.port}";
    public_url = cfg.publicUrl;
    log = {
      format = "json";
      level = cfg.logLevel;
    };
    signup.mode = cfg.signupMode;
    web = lib.optionalAttrs cfg.web.enable { dir = "${cfg.web.package}"; };
    proxy.trust_forwarded_for = cfg.trustForwardedFor;
    storage = {
      vaults = {
        kind = "s3";
        inherit (cfg.s3)
          endpoint
          bucket
          region
          prefix
          ;
        path_style = cfg.s3.pathStyle;
        allow_http = cfg.s3.allowHttp;
        credentials = {
          access_key_id = accessKeyPlaceholder;
          secret_access_key = secretKeyPlaceholder;
        };
      };
      accounts = {
        kind = "sqlite";
        path = "/var/lib/allmend-server/accounts.db";
      };
    };
  } cfg.settings;

  configTemplate = toml.generate "allmend-server.toml" serverSettings;

  # Reads S3_ACCESS_KEY / S3_SECRET_KEY from the env-format credential into one file each.
  loadS3Keys = ''
    set -a
    # shellcheck disable=SC1091
    . "$CREDENTIALS_DIRECTORY/s3"
    set +a
    : "''${S3_ACCESS_KEY:?credentialsFile must set S3_ACCESS_KEY}"
    : "''${S3_SECRET_KEY:?credentialsFile must set S3_SECRET_KEY}"
    umask 077
    printf '%s' "$S3_ACCESS_KEY" > "$RUNTIME_DIRECTORY/s3-access-key"
    printf '%s' "$S3_SECRET_KEY" > "$RUNTIME_DIRECTORY/s3-secret-key"
  '';

  writeServerConfig = pkgs.writeShellScript "allmend-server-config" ''
    set -euo pipefail
    ${loadS3Keys}
    install -m 0600 ${configTemplate} "$RUNTIME_DIRECTORY/allmend-server.toml"
    ${pkgs.replace-secret}/bin/replace-secret '${accessKeyPlaceholder}' \
      "$RUNTIME_DIRECTORY/s3-access-key" "$RUNTIME_DIRECTORY/allmend-server.toml"
    ${pkgs.replace-secret}/bin/replace-secret '${secretKeyPlaceholder}' \
      "$RUNTIME_DIRECTORY/s3-secret-key" "$RUNTIME_DIRECTORY/allmend-server.toml"
    rm -f "$RUNTIME_DIRECTORY/s3-access-key" "$RUNTIME_DIRECTORY/s3-secret-key"
  '';

  writeSeaweedIdentities = pkgs.writeShellScript "allmend-seaweedfs-identities" ''
    set -euo pipefail
    ${loadS3Keys}
    ${pkgs.jq}/bin/jq -n \
      --rawfile ak "$RUNTIME_DIRECTORY/s3-access-key" \
      --rawfile sk "$RUNTIME_DIRECTORY/s3-secret-key" \
      '{identities: [{name: "allmend-server",
         credentials: [{accessKey: $ak, secretKey: $sk}],
         actions: ["Read", "Write", "List"]}]}' \
      > "$RUNTIME_DIRECTORY/s3.json"
    rm -f "$RUNTIME_DIRECTORY/s3-access-key" "$RUNTIME_DIRECTORY/s3-secret-key"
  '';

  hardening = {
    DynamicUser = true;
    NoNewPrivileges = true;
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    RestrictAddressFamilies = [
      "AF_INET"
      "AF_INET6"
      "AF_UNIX"
    ];
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
    CapabilityBoundingSet = "";
    UMask = "0077";
  };
in
{
  options.services.allmend-server = {
    enable = mkEnableOption "allmend-server, Allmend's sync server (remote MCP at /mcp)";

    package = mkOption {
      type = types.package;
      default = flake.packages.${system}.allmend-server;
      defaultText = lib.literalExpression "allmend.packages.\${system}.allmend-server";
      description = "The allmend-server package.";
    };

    web = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Serve the web app at / (`[web] dir`): sign in from a browser or phone.";
      };
      package = mkOption {
        type = types.package;
        default = flake.packages.${system}.allmend-web;
        defaultText = lib.literalExpression "allmend.packages.\${system}.allmend-web";
        description = "The web app build (a folder with its index.html).";
      };
    };

    publicUrl = mkOption {
      type = types.str;
      example = "https://tasks.example.com";
      description = "The public https:// URL the reverse proxy serves (OAuth issuer, MCP resource).";
    };

    listenAddress = mkOption {
      type = types.str;
      default = "127.0.0.1";
      description = "Address to listen on. Keep loopback behind a reverse proxy.";
    };

    port = mkOption {
      type = types.port;
      default = 8790;
      description = "Port to listen on.";
    };

    signupMode = mkOption {
      type = types.enum [
        "first-user"
        "open"
      ];
      default = "first-user";
      description = "`first-user`: only the first account may sign up. `open`: anyone may.";
    };

    trustForwardedFor = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Trust X-Forwarded-For (rate limits per client). Only with a reverse proxy on this host
        and the server on loopback.
      '';
    };

    logLevel = mkOption {
      type = types.str;
      default = "info";
      description = "A tracing filter, e.g. `info,allmend_server=debug`.";
    };

    credentialsFile = mkOption {
      type = types.path;
      example = "/run/agenix/allmend-s3";
      description = ''
        Environment file with `S3_ACCESS_KEY` and `S3_SECRET_KEY`: the key the server uses for
        the vault store and, with `seaweedfs.enable`, the identity SeaweedFS accepts.
      '';
    };

    s3 = {
      endpoint = mkOption {
        type = types.str;
        default = "http://127.0.0.1:${toString sw.s3Port}";
        defaultText = lib.literalExpression ''"http://127.0.0.1:''${toString cfg.seaweedfs.s3Port}"'';
        description = "S3 endpoint. Must support create-only writes (checked at start).";
      };
      bucket = mkOption {
        type = types.str;
        default = "vaults";
        description = "Bucket for vault data.";
      };
      region = mkOption {
        type = types.str;
        default = "us-east-1";
        description = "S3 region (SeaweedFS ignores it).";
      };
      prefix = mkOption {
        type = types.str;
        default = "vaults/";
        description = "Key prefix inside the bucket.";
      };
      pathStyle = mkOption {
        type = types.bool;
        default = sw.enable;
        defaultText = lib.literalExpression "cfg.seaweedfs.enable";
        description = "Path-style requests (SeaweedFS, MinIO).";
      };
      allowHttp = mkOption {
        type = types.bool;
        default = sw.enable;
        defaultText = lib.literalExpression "cfg.seaweedfs.enable";
        description = "Allow plain HTTP to the store (only for a store on loopback/private network).";
      };
    };

    settings = mkOption {
      type = toml.type;
      default = { };
      example = {
        gc.retention_days = 90;
      };
      description = ''
        Extra allmend-server.toml settings, merged over the ones above. Every key:
        crates/allmend-server/src/config.rs (unknown keys are refused).
      '';
    };

    seaweedfs = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Run a local SeaweedFS (master, volume, filer, S3 on loopback) as the vault store.";
      };
      package = mkOption {
        type = types.package;
        default = flake.inputs.nixpkgs.legacyPackages.${system}.seaweedfs;
        defaultText = lib.literalExpression "allmend.inputs.nixpkgs.legacyPackages.\${system}.seaweedfs";
        description = "SeaweedFS package (the allmend flake's nixpkgs: a recent one, as upstream tests).";
      };
      # Away from SeaweedFS's defaults (9333, 8080, 8888, 8333), which other services take;
      # each also uses port + 10000 for gRPC.
      masterPort = mkOption {
        type = types.port;
        default = 9533;
        description = "SeaweedFS master port (gRPC: +10000).";
      };
      volumePort = mkOption {
        type = types.port;
        default = 9534;
        description = "SeaweedFS volume server port (gRPC: +10000).";
      };
      filerPort = mkOption {
        type = types.port;
        default = 9535;
        description = "SeaweedFS filer port (gRPC: +10000).";
      };
      s3Port = mkOption {
        type = types.port;
        default = 9536;
        description = "SeaweedFS S3 gateway port.";
      };
      volumeSizeLimitMB = mkOption {
        type = types.ints.positive;
        default = 1024;
        description = "Size of each volume file; the default 30000 preallocates far more than a task vault needs.";
      };
    };
  };

  config = mkIf cfg.enable {
    systemd.services.allmend-seaweedfs = mkIf sw.enable {
      description = "SeaweedFS (allmend-server's vault store)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = hardening // {
        ExecStartPre = writeSeaweedIdentities;
        ExecStart = lib.escapeShellArgs [
          "${sw.package}/bin/weed"
          "server"
          "-ip=127.0.0.1"
          "-ip.bind=127.0.0.1"
          "-dir=/var/lib/allmend-seaweedfs"
          "-master.port=${toString sw.masterPort}"
          "-master.volumeSizeLimitMB=${toString sw.volumeSizeLimitMB}"
          "-volume.port=${toString sw.volumePort}"
          "-filer"
          "-filer.port=${toString sw.filerPort}"
          "-s3"
          "-s3.port=${toString sw.s3Port}"
          "-s3.config=/run/allmend-seaweedfs/s3.json"
        ];
        LoadCredential = [ "s3:${cfg.credentialsFile}" ];
        StateDirectory = "allmend-seaweedfs";
        RuntimeDirectory = "allmend-seaweedfs";
        Restart = "on-failure";
        RestartSec = 5;
        # SeaweedFS's Go runtime needs W^X off.
        MemoryDenyWriteExecute = false;
        # It waits out its own shutdown grace (~40s) otherwise; its writes are already durable.
        TimeoutStopSec = 15;
      };
    };

    # One-shot: create the bucket once the master answers (idempotent), as compose's init does.
    systemd.services.allmend-seaweedfs-bucket = mkIf sw.enable {
      description = "Create allmend-server's SeaweedFS bucket";
      wantedBy = [ "multi-user.target" ];
      requires = [ "allmend-seaweedfs.service" ];
      after = [ "allmend-seaweedfs.service" ];
      path = [ sw.package ];
      script = ''
        for _ in $(seq 1 90); do
          out=$(echo "s3.bucket.create -name ${cfg.s3.bucket}" \
            | weed shell -master=127.0.0.1:${toString sw.masterPort} 2>&1) || true
          case "$out" in
            *"created bucket"* | *"already exist"*) echo "bucket ${cfg.s3.bucket} ready"; exit 0 ;;
          esac
          sleep 2
        done
        echo "$out"
        exit 1
      '';
      serviceConfig = hardening // {
        Type = "oneshot";
        RemainAfterExit = true;
        MemoryDenyWriteExecute = false;
      };
    };

    systemd.services.allmend-server = {
      description = "allmend-server (Allmend sync server and remote MCP)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ] ++ lib.optional sw.enable "allmend-seaweedfs-bucket.service";
      requires = lib.optional sw.enable "allmend-seaweedfs-bucket.service";
      environment.ALLMEND_SERVER_CONFIG = "/run/allmend-server/allmend-server.toml";
      serviceConfig = hardening // {
        ExecStartPre = writeServerConfig;
        ExecStart = "${cfg.package}/bin/allmend-server --config /run/allmend-server/allmend-server.toml serve";
        LoadCredential = [ "s3:${cfg.credentialsFile}" ];
        StateDirectory = "allmend-server";
        RuntimeDirectory = "allmend-server";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };
  };
}
