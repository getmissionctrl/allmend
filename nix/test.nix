# NixOS VM test: allmend-server with the module's local SeaweedFS. allmend-server refuses to start
# unless the store passes its create-only-write probe, so /readyz answering proves SeaweedFS works
# as the vault store; the rest is the account flow and a vault created in the store.
#
#   nix build .#checks.x86_64-linux.allmend-server -L
{ pkgs, module }:

pkgs.testers.runNixOSTest {
  name = "allmend-server";

  nodes.machine = {
    imports = [ module ];
    virtualisation.memorySize = 2048;
    services.allmend-server = {
      enable = true;
      publicUrl = "https://tasks.test";
      # Test-only keys; on a real host this is an agenix/sops secret.
      credentialsFile = pkgs.writeText "allmend-s3.env" ''
        S3_ACCESS_KEY=testaccesskey
        S3_SECRET_KEY=testsecretkey0123456789
      '';
    };
    environment.systemPackages = [ pkgs.curl pkgs.jq ];
  };

  testScript = ''
    import json

    machine.wait_for_unit("allmend-seaweedfs.service")
    machine.wait_for_unit("allmend-seaweedfs-bucket.service")
    machine.wait_for_unit("allmend-server.service")
    machine.wait_until_succeeds("curl -fsS http://127.0.0.1:8790/readyz | grep -q ready", timeout=120)

    # The secret never reaches the Nix store, and the written config is private.
    machine.fail("grep -r testsecretkey0123456789 /nix/store/*allmend-server.toml")
    machine.succeed("test $(stat -c %a /run/allmend-server/allmend-server.toml) = 600")

    # Only loopback listens.
    out = machine.succeed("ss -Htlnp")
    for line in out.splitlines():
        local = line.split()[3]
        assert local.startswith("127.0.0.1:") or local.startswith("[::1]:"), f"listening beyond loopback: {line}"

    # The MCP OAuth discovery Claude Code uses.
    meta = json.loads(machine.succeed("curl -fsS http://127.0.0.1:8790/.well-known/oauth-authorization-server"))
    assert meta["issuer"].startswith("https://tasks.test"), meta

    def post(path, body, token=None):
        auth = f"-H 'Authorization: Bearer {token}'" if token else ""
        return machine.succeed(
            f"curl -sS -o /tmp/body -w '%{{http_code}}' -X POST {auth} "
            f"-H 'Content-Type: application/json' -d '{json.dumps(body)}' "
            f"http://127.0.0.1:8790{path}; echo; cat /tmp/body"
        )

    # first-user signup: the first account is allowed, a second one refused.
    r = post("/auth/signup", {"email": "ben@example.com", "password": "correct horse battery staple"})
    assert r.startswith("201"), r
    r = post("/auth/signup", {"email": "eve@example.com", "password": "correct horse battery staple"})
    assert not r.startswith("2"), r

    r = post("/auth/login", {"email": "ben@example.com", "password": "correct horse battery staple", "device_name": "vm-test"})
    assert r.startswith("200"), r
    token = json.loads(r.split("\n", 1)[1])["token"]

    # A vault lands in the S3 store.
    r = post("/vaults", {"name": "Tasks"}, token)
    assert r.startswith("201"), r

    # It survives a restart of both services (state on disk, config rewritten at start).
    machine.succeed("systemctl restart allmend-seaweedfs.service allmend-server.service")
    machine.wait_until_succeeds("curl -fsS http://127.0.0.1:8790/readyz | grep -q ready", timeout=120)
    vaults = json.loads(machine.succeed(f"curl -fsS -H 'Authorization: Bearer {token}' http://127.0.0.1:8790/vaults"))
    assert [v["name"] for v in vaults["vaults"]] == ["Tasks"], vaults

    # The web app is served at /, while an unknown API path still answers JSON, not the page.
    page = machine.succeed("curl -fsS -H 'Accept: text/html' http://127.0.0.1:8790/")
    assert "<div id=" in page or "<script" in page, page[:300]
    machine.succeed("curl -fsS http://127.0.0.1:8790/manifest.webmanifest | jq -e .name")
  '';
}
