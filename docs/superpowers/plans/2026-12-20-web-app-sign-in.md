# Web app with sign-in, served by allmend-server — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ben opens https://tasks.iter.ae in a browser (desktop or phone), signs in with his
account, and works on the shared "Tasks" vault in the existing React UI, with every change syncing
to and from the server (agents' MCP writes, `allmend watch` clones on other machines).

**Architecture:** The web slice of upstream's accepted app-sync proposal, built the way that
proposal designs it so the work can go upstream or be dropped for upstream's version without
conflict: `allmend-server` serves the web build at `/` and accepts an HttpOnly cookie session
(§3.11, §3.13); `vault-core`'s `SyncTransport` becomes async so the one `SyncClient` runs in WASM
(§3.13, §4.3); `vault-wasm` gets a `fetch` transport and sync bindings; the web app signs in,
downloads the account's vaults into OPFS (§3.2a rows 2–4) and runs a round after each write, on
each server event, on focus and every 5 minutes (§3.3).

**Tech Stack:** Rust (axum 0.8, tower-http 0.7, wasm-bindgen 0.2.130, web-sys), TypeScript/React
(Vite, vitest, Playwright), Nix (flake packages + NixOS module + VM test).

**Spec:** `docs/proposals/app-sync.md` (accepted 2026-12-19): §3.1 (web row), §3.2a rows 2, 3, 4,
10, §3.3, §3.4, §3.10, §3.11 (TLS, web CSP, cookies), §3.13, §4.2, §4.3, §5 (server and web
tests), §6 steps 3, 8, 9 (web subset). Rules: `CLAUDE.md` "Non-negotiable rules".

**Relation to upstream:** upstream begins steps 3 and 8 on 2026-12-21 (`.agents/work/main.md`).
Before Task 1, check `git fetch upstream && git log upstream/main` for those steps; take theirs
for any task already landed, and rebase this branch on it. Not in this plan (upstream's desktop
and later steps): desktop sign-in and runners (4–7), conflict cards (2), the cross-process lock
(1), `POST /client-errors`, the phone layout (17), service worker/PWA (18).

## Global Constraints

- Every source file starts with `// SPDX-License-Identifier: AGPL-3.0-or-later` (`make licence-check`).
- `make check` passes before a task is declared done (in the Nix dev shell: `ALLMEND_SETUP=1` is set; `nix develop` then `make check`).
- Cookie: name `allmend_session`, attributes `HttpOnly; Secure; SameSite=Strict; Path=/`, value a device token (`vlt_dev_…`); the server stores only its hash (R-3.8.5).
- Every state-changing request authenticated by the cookie carries `X-Allmend-Client: web`; without it: 403, code `client_header_required` (§3.11 *(convention)*).
- Web CSP stays `connect-src 'self'` (+ the existing `ipc:` entries); the app talks only to the origin that served it (§3.11, §Q2).
- Every write the web client makes is by the actor `app` (R-3.12.5); pulled changes keep the server's actor.
- Login failures log at info, never error; no token, password or email in any log line (E9, R-3.8.14).
- Every new UI string is in all twelve catalogues (en-US, en-GB, de-DE, de-CH, fr, it, es, nl, sv, da, nb, fi), written for the market; de-CH never uses ß.
- Fix the code, not the tests: existing tests in `crates/vault-core/src/sync/tests.rs` stay unchanged and green through Task 3.
- Nothing in the UI waits for the network except sign-in, the vault list and the first download (§3.10).

## Review Focus

1. **Two tabs on one vault** — both run rounds; expect one round at a time per vault via `navigator.locks` (§3.2a row 10). Test in Task 5.
2. **Cookie revoked or expired while editing** — a 401 mid-round; expect status *Signed out*, edits kept locally and pushed after signing in again (§3.2a row 4). Test in Task 5.
3. **Offline (server unreachable)** — expect *Offline · N waiting*, backoff 1 s → 60 s, no error toast, no error log (§3.4, §3.10). Test in Task 5.
4. **An edit made while a round is in flight** — expect the edit survives: the round's writes go through the mirror and the flush's content check (R-3.12.2), never a blind overwrite. Test in Task 4.
5. **Unknown API path with a browser `Accept` header** — the SPA fallback must not turn API 404s into `index.html`: only `GET`/`HEAD` with `Accept` containing `text/html` and a path outside the API prefixes gets the page. Test in Task 2.

---

## File Structure

| File | Responsibility |
|---|---|
| `crates/allmend-server/src/http/session_cookie.rs` (new) | Cookie read/write, the client-header guard |
| `crates/allmend-server/src/http/extract.rs` | `bearer()` falls back to the cookie |
| `crates/allmend-server/src/http/accounts.rs` | `login` with `session: "cookie"`, `logout` clears it |
| `crates/allmend-server/src/http/web.rs` (new) | Static assets at `/`, SPA fallback |
| `crates/allmend-server/src/config.rs` | `[web] root` |
| `crates/allmend-server/tests/db/cases/web_session.rs` (new) | Cookie session, header guard, isolation, assets |
| `crates/vault-core/src/sync/transport.rs`, `client.rs`, `confirm.rs`, `runner.rs`, `http.rs`, `mod.rs` | Async transport, native `block_on` |
| `crates/vault-wasm/src/fetch.rs` (new) | `FetchTransport` |
| `crates/vault-wasm/src/bindings.rs` | `syncRound`, `cloneConfig` bindings |
| `crates/vault-wasm/js/src/server.ts` (new) | Sign-in, `/me/devices`, `/vaults`, events (EventSource) |
| `crates/vault-wasm/js/src/syncLoop.ts` (new) | Round scheduling, Web Lock, status |
| `app/src/core/wasm.ts` | Server vaults open into OPFS `server:<id>`; `syncStatus` real |
| `app/src/platform/web.ts`, `app/src/runtime.ts` | Server mode detection |
| `app/src/shell/SignIn.tsx` (new) | Sign-in screen |
| `app/src/shell/SyncStatusIndicator.tsx`, `app/src/shell/views/SettingsView.tsx` | Status per vault; account + sign out |
| `app/src/i18n/locales/*` | New strings ×12 |
| `app/src/test/e2e/serverSync.e2e.ts` (new) | Web journeys against a real server |
| `nix/packages.nix`, `nix/module.nix`, `nix/test.nix` | `allmend-web` package, `web.enable`, VM test |

---

### Task 1: Cookie session on the server

**Files:**
- Create: `crates/allmend-server/src/http/session_cookie.rs`
- Modify: `crates/allmend-server/src/http/extract.rs:82-86` (`bearer`), `crates/allmend-server/src/http/accounts.rs:127-148` (`login`), `logout`, `crates/allmend-server/src/http/mod.rs` (module, route docs at the top)
- Test: `crates/allmend-server/tests/db/cases/web_session.rs` (+ register in `cases/mod.rs`)

**Interfaces:**
- Produces: `POST /auth/login` body gains optional `"session": "cookie"`; then the response sets `Set-Cookie: allmend_session=<token>; HttpOnly; Secure; SameSite=Strict; Path=/` and its JSON is `{device, user}` with no `token`. `POST /auth/logout` with the cookie revokes the device and answers `Set-Cookie: allmend_session=; Max-Age=0; Path=/; HttpOnly; Secure; SameSite=Strict`.
- Produces: `session_cookie::token(headers: &HeaderMap) -> Option<&str>`, `session_cookie::set(token: &str) -> HeaderValue`, `session_cookie::clear() -> HeaderValue`, and the rule in `bearer(parts)`: the `Authorization` header wins; else the cookie; with the cookie and a method other than GET/HEAD/OPTIONS, `X-Allmend-Client: web` is required, else `ApiError` 403 `client_header_required` (new variant in `error.rs`, mapped like the other 403s).

- [ ] **Step 1: Write the failing tests** in `web_session.rs`, against the real database (both SQLite and Postgres, as the other `cases/` do):
  - `cookie_login_sets_http_only_cookie_and_hides_token`: login with `"session":"cookie"` → 200; `Set-Cookie` contains `allmend_session=vlt_dev_`, `HttpOnly`, `Secure`, `SameSite=Strict`, `Path=/`; body has no `token` key.
  - `cookie_reaches_every_sync_route`: with only the cookie: `GET /me` 200, `GET /vaults` 200, `POST /vaults` (with header) 201, `GET /vaults/{id}/head` 200, `GET /vaults/{id}/manifest` 200, `POST /vaults/{id}/push` (with header) succeeds.
  - `cookie_write_without_client_header_is_refused`: `POST /vaults` with cookie, no header → 403 `client_header_required`; nothing created (`GET /vaults` unchanged).
  - `bearer_writes_need_no_client_header`: the CLI's path is unchanged.
  - `cookie_logout_revokes_and_clears`: logout → `Max-Age=0`; the old cookie on `GET /me` → 401.
  - `cookie_isolation_across_vaults` (in `isolation.rs`'s style): user B's cookie on user A's vault `head`, `manifest`, `changes`, `blobs`, `push`, `events` → 404 each, as bearer auth answers.
- [ ] **Step 2: Run** `cargo test -p allmend-server --test db web_session` — expected FAIL (no cookie support).
- [ ] **Step 3: Implement** `session_cookie.rs` and the `bearer()` fallback; `login` reads `session: Option<SessionKind>` (`#[serde(rename_all = "lowercase")] enum SessionKind { Cookie }`) from `LoginRequest`. Parse `Cookie` headers by splitting on `;`, trimming, exact name match; no new crate.
- [ ] **Step 4: Run** the test file and `cargo test -p allmend-server` — expected PASS, no unexpected error logs.
- [ ] **Step 5: Spec + commit.** Add the cookie session to `docs/SPEC.md` 3.8 (login/logout) as R-3.8.x lines citing app-sync §3.11; `git commit -m "Server: cookie session for the web app, with the client header on writes"`.

### Task 2: The server serves the web build at `/`

**Files:**
- Create: `crates/allmend-server/src/http/web.rs`
- Modify: `crates/allmend-server/src/config.rs` (new `WebConfig { root: Option<PathBuf> }` under `Config.web`, `#[serde(default)]`), `crates/allmend-server/src/http/mod.rs:189` (fallback), `crates/allmend-server/Cargo.toml` (tower-http feature `fs`), `deploy/` example config
- Test: `crates/allmend-server/tests/db/cases/web_session.rs` (same file, `assets_*` tests)

**Interfaces:**
- Consumes: `Config.web.root` — a directory holding the Vite build (`index.html`, `assets/`).
- Produces: with `root` set: `GET /` → `index.html` (`Cache-Control: no-cache`); `GET /assets/<file>` → the file (`Cache-Control: public, max-age=31536000, immutable`); any other `GET`/`HEAD` whose `Accept` contains `text/html` and whose first path segment is not an API prefix (`auth`, `me`, `vaults`, `invites`, `agent-tokens`, `oauth`, `mcp`, `.well-known`, `healthz`, `readyz`) → `index.html`; everything else keeps the JSON `ApiError::NotFound`. With `root` unset, behaviour is exactly today's.

- [ ] **Step 1: Write the failing tests:** `assets_index_at_root`, `assets_hashed_file_immutable`, `assets_spa_route_gets_index` (`GET /today`, `Accept: text/html` → index), `assets_api_404_stays_json` (`GET /vaults/nope/xyz`, `Accept: text/html,*/*` → JSON 404 with `urn:allmend:problem:not_found`), `assets_off_without_root` (`GET /` → JSON 404). The test server gets a temp dir with a fake `index.html` and `assets/app-abc123.js`.
- [ ] **Step 2: Run** — expected FAIL.
- [ ] **Step 3: Implement** `web::router(root: &Path) -> Router<AppState>` with `tower_http::services::ServeDir` for `/assets` and a fallback handler `web::page_or_not_found(method, uri, headers)`; wire it in `router()` only when `config.web.root` is `Some`. Log the root once at startup at info.
- [ ] **Step 4: Run** — expected PASS.
- [ ] **Step 5: Commit** `"Server: the web build at /, with the API's 404s kept"`.

### Task 3: Async `SyncTransport`, native `block_on` (upstream step 8)

**Files:**
- Modify: `crates/vault-core/src/sync/transport.rs:91-…` (trait + `MemoryServer` impl), `client.rs`, `confirm.rs`, `runner.rs`, `http.rs`, `mod.rs`; `crates/vault-cli/src/remote.rs` callers; `crates/vault-core/Cargo.toml`
- Test: existing `crates/vault-core/src/sync/tests.rs` unchanged; `crates/vault-cli/tests/sync_e2e.rs` unchanged

**Interfaces:**
- Produces (in `transport.rs`):
  ```rust
  #[cfg(not(target_arch = "wasm32"))]
  pub type TransportFuture<'a, T> = futures_util::future::BoxFuture<'a, Result<T, TransportError>>;
  #[cfg(target_arch = "wasm32")]
  pub type TransportFuture<'a, T> = futures_util::future::LocalBoxFuture<'a, Result<T, TransportError>>;
  /// `Send + Sync` natively; nothing on wasm32, where `JsValue` is neither.
  pub trait MaybeSendSync {}
  #[cfg(not(target_arch = "wasm32"))]
  impl<T: Send + Sync> MaybeSendSync for T {}
  #[cfg(target_arch = "wasm32")]
  impl<T> MaybeSendSync for T {}
  ```
  `pub trait SyncTransport: MaybeSendSync` with `head`, `changes`, `manifest`, `get_blob`, `missing_blobs`, `put_blob`, `push`, `role` returning `TransportFuture<'_, T>` (same `T`s as today). `events()` stays synchronous and `#[cfg(not(target_arch = "wasm32"))]` (the web follows events in TypeScript, Task 5).
- Produces (in `client.rs`): `pub async fn sync_async(&self) -> Result<SyncReport, SyncError>` (the round, no lock held across an `.await` other than the round lock, which becomes a `futures_util::lock::Mutex` or an `AtomicBool` guard), and natively `pub fn sync(&self) -> Result<SyncReport, SyncError> { futures_util::executor::block_on(self.sync_async()) }`. The same pattern for `confirmed` (`confirmed_async` + native wrapper).
- Native `HttpTransport` keeps blocking `reqwest`; each method returns `Box::pin(std::future::ready(…))`.

- [ ] **Step 1:** `cargo test -p vault-core sync` and `cargo test -p vault-cli --test sync_e2e` — record green baseline.
- [ ] **Step 2:** Convert the trait, `MemoryServer`, `HttpTransport`, client, confirm, runner; add `futures-util` feature `executor` to vault-core.
- [ ] **Step 3:** `cargo build -p vault-core --target wasm32-unknown-unknown --no-default-features` succeeds with `client` compiled (remove `client`/`confirm` from any wasm cfg exclusion).
- [ ] **Step 4:** Run Step 1's commands — expected PASS with **no test file changed** (`git diff --stat -- '*tests*'` empty).
- [ ] **Step 5: Commit** `"Core: the sync transport is async; native code blocks on it (app-sync step 8)"`.

### Task 4: `vault-wasm` fetch transport and sync bindings

**Files:**
- Create: `crates/vault-wasm/src/fetch.rs`
- Modify: `crates/vault-wasm/src/bindings.rs` (`WebVault`), `crates/vault-wasm/Cargo.toml` (web-sys features `Request`, `RequestInit`, `RequestCredentials`, `Headers`, `Response`, `Window`, `WorkerGlobalScope`), `crates/vault-wasm/js/src/client.ts` (`VaultClient.sync`)
- Test: `crates/vault-wasm/src/tests.rs` (wasm-bindgen-test against `MemoryServer`), `crates/vault-wasm/js/src/*.test.ts`

**Interfaces:**
- Produces: `FetchTransport::new(vault_id: VaultId) -> Self` — requests go to the page's origin (`/vaults/{id}/…`, paths and bodies exactly as `HttpTransport` sends them), `credentials: "same-origin"`, `X-Allmend-Client: web` on every non-GET; status codes map to `TransportError` exactly as `HttpTransport` maps them (`crates/vault-core/src/sync/http.rs`), and a rejected `fetch` promise (network failure) → `Offline`.
- Produces: `WebVault.syncRound(vaultId: string, deviceId: string, deviceName: string): Promise<{ status: "synced" | "offline" | "signedOut" | "accessLost" | "error", rev?: number, pending: number, changed: string[], skipped: string[] }>` — runs `SyncClient::sync_async` over a `Vault` opened on the session's `MirrorFs` (same `Arc`), then `Session::changed_files(updated ∪ merged)` (re-index without new history: the client already recorded pulled changes with the server's actors), and returns the changed note paths.
- Produces: `cloneConfig(vaultId: string): Promise<Uint8Array>` — the vault's `.allmend/config.toml` from the server's manifest, or a new config named for the vault, as `allmend clone` does (`crates/vault-cli/src/remote.rs:855-884`).
- Produces: `VaultClient.sync(vaultId, deviceId, deviceName)` — queued like a write and flushed after (R-3.12.4).

- [ ] **Step 1: Write the failing tests** (wasm-bindgen-test, `MemoryServer` as transport through a test-only constructor): `sync_round_pulls_a_remote_task` (server has `Inbox.md` with a task → after the round the session's `queryTasks` lists it and `changed` contains `Inbox.md`); `sync_round_pushes_an_app_write` (app adds a task → round → server manifest has it, actor `app`); `edit_during_round_survives` (Review Focus 4: write a note between the round's pull and its flush → both texts present after the next round, no conflict lost); `unauthorized_maps_to_signed_out`.
- [ ] **Step 2: Run** `make wasm-js-test` (and the wasm-bindgen-test runner used by `make wasm`) — expected FAIL.
- [ ] **Step 3: Implement** `fetch.rs` (global `fetch` from `Window` or `WorkerGlobalScope`), the bindings, and `VaultClient.sync`.
- [ ] **Step 4: Run** — expected PASS.
- [ ] **Step 5: Commit** `"Web client: a fetch transport and sync rounds on the mirror (app-sync step 9, core part)"`.

### Task 5: The web app signs in and syncs

**Files:**
- Create: `crates/vault-wasm/js/src/server.ts`, `crates/vault-wasm/js/src/syncLoop.ts`, `app/src/shell/SignIn.tsx`
- Modify: `app/src/runtime.ts`, `app/src/platform/web.ts`, `app/src/platform/api.ts` (`PlatformApi.server`), `app/src/core/wasm.ts` (open server vaults, `syncStatus`, events), `app/src/core/types.ts:1983` (`SyncStatus` gains `signedOut`, `accessLost`, and `vault` on the event), `app/src/shell/SyncStatusIndicator.tsx`, `app/src/shell/views/SettingsView.tsx`, `app/src/i18n/locales/*`
- Test: vitest beside each file; `app/src/test/e2e/serverSync.e2e.ts`

**Interfaces:**
- Consumes: Task 1's endpoints, Task 4's `VaultClient.sync` and `cloneConfig`.
- Produces: `server.ts`: `probe(): Promise<"signedIn" | "signedOut" | "noServer">` (`GET /me`: 200 / 401 / anything else, e.g. the Vite dev server); `signIn(email, password, deviceName): Promise<void>` (`POST /auth/login` with `session: "cookie"`); `signOut(): Promise<void>`; `currentDevice(): Promise<{ id: string; name: string }>` (`GET /me/devices`, the entry with `current: true`); `serverVaults(): Promise<{ id: string; name: string }[]>` (`GET /vaults`); `followEvents(vaultId, onEvent): () => void` (`EventSource('/vaults/{id}/events')`, reopened after 2× the keep-alive interval without a message).
- Produces: `syncLoop.ts`: `startSyncLoop(vaultId, round: () => Promise<RoundResult>, onStatus: (s: SyncStatus) => void): { nudge(): void; stop(): void }` — a round at start, 1 s after `nudge()` (debounced), on each `head`/`rev`/`resync` event, on `visibilitychange` to visible, every 300 s; backoff 1 s doubling to 60 s on `offline`; stops on `signedOut`/`accessLost`; each round inside `navigator.locks.request("allmend-sync:" + vaultId, …)`.
- Behaviour: in server mode, signed out → `SignIn` screen (email, password, device name defaulting to `"<browser> on <OS>"` from `navigator.userAgentData` or "Browser"); signed in → every vault from `serverVaults()` opens from OPFS folder `server:<id>`, created on first open by writing `cloneConfig(id)` to `.allmend/config.toml` and running the first round before the UI shows it (§3.2a row 2; row 3 is the same path). The local-only vault choices (browser storage, picked folder) are hidden in server mode. Every app write nudges its vault's loop. Settings shows the signed-in email and **Sign out**, which asks first when any vault has pending changes (§3.2a row 3, §Q6).

- [ ] **Step 1: Write the failing vitest tests:** `syncLoop` (fake timers + fake lock): debounce, events trigger, focus trigger, 300 s safety round, backoff sequence 1,2,4,…,60, stop on `signedOut`, one round at a time under the lock (Review Focus 1); `server.probe` mapping; `SignIn` submits and shows "wrong email or password" on 401 without logging; `SyncStatusIndicator` shows the most urgent of several vaults (error > accessLost > signedOut > offline > syncing > synced); i18n completeness passes for the new keys.
- [ ] **Step 2: Write the failing e2e** `serverSync.e2e.ts` (Playwright, the web build served by a real `allmend-server` + SeaweedFS from `test-support`; add a fixture starting it with `[web] root` = the built `app/dist`):
  1. sign in → the server vault's task (created through the API before) shows in Today;
  2. complete it in the browser → `GET /vaults/{id}/manifest` + blob shows `[x]` within 5 s;
  3. an agent token completes another task through `/mcp` → it shows done in the browser within 5 s, with the agent's name in Changes;
  4. revoke the device (`DELETE /me/devices/{id}` by bearer) → status *Signed out*; edit a task; sign in again → the edit reaches the server (Review Focus 2);
  5. block the network (`page.route('**/vaults/**', r => r.abort())`) → *Offline · 1 waiting* after an edit, no error shown; unblock → synced (Review Focus 3);
  6. clear OPFS (`navigator.storage.getDirectory()` → remove `server:<id>`) and reload → the vault downloads again (§3.2a row 3).
- [ ] **Step 3: Run** `cd app && npx vitest run` and `make app-e2e-web` — expected FAIL.
- [ ] **Step 4: Implement** the files above; add the strings to all twelve catalogues, written per market.
- [ ] **Step 5: Run** vitest, `make app-e2e-web`, then `make check` — expected PASS.
- [ ] **Step 6: Spec + commit.** Update `docs/SPEC.md` 3.12 (web client: server mode) and 06's web specifics, citing app-sync; `git commit -m "Web app: sign in to the server that serves it, open its vaults, keep them in sync"`.

### Task 6: Nix package, module option and VM test

**Files:**
- Modify: `nix/packages.nix` (new `allmend-web`), `nix/module.nix` (`web.enable`, default `true`), `nix/test.nix`, `flake.nix` (export `allmend-web`)

**Interfaces:**
- Produces: `packages.<system>.allmend-web` — the Vite build (`npm run build` in `app/` after the wasm build the `allmend-app` derivation already does; share that wasm step as a `let` binding, don't build it twice) installed as `$out/share/allmend-web/{index.html,assets/}`.
- Produces: `services.allmend-server.web.enable` (bool, default `true`) → `settings.web.root = "${cfg.web.package}/share/allmend-web"`; `web.package` defaults to the flake's `allmend-web`.

- [ ] **Step 1: Extend `nix/test.nix`:** `GET /` with `Accept: text/html` returns HTML containing `<div id="root">` (or the app's mount id); cookie login (`curl -c jar`) then `GET /vaults` with `-b jar` → 200 listing `Tasks`; `POST /vaults` with the cookie and no `X-Allmend-Client` → 403.
- [ ] **Step 2: Run** `nix build .#checks.x86_64-linux.allmend-server -L` — expected FAIL.
- [ ] **Step 3: Implement** the package and option.
- [ ] **Step 4: Run** the VM test and `nix build .#allmend-web .#allmend-app .#allmend .#allmend-server` — expected PASS.
- [ ] **Step 5: Commit** `"Nix: allmend-web, served by the module; the VM test signs in by cookie"`.

### Task 7: Deploy to tasks.iter.ae

**Files (in `~/dev/missionctrl-infra`, branch from local `main`):**
- Modify: `flake.lock` (`nix flake update allmend`); `nix/scape/default.nix` needs no change (`web.enable` defaults on; Caddy already proxies everything to the server).

- [ ] **Step 1:** Push the allmend branch to the fork; `nix flake update allmend`; build scape's toplevel to its own out-link; `nix store diff-closures /run/current-system <out>` shows only allmend-server/allmend-web changes.
- [ ] **Step 2:** `cachix push missionctrl <out>` and `cachix deploy activate` with `{agents:{scape:<out>}}`; check `readlink /run/current-system` on scape (ignore the known docker-lsp "Failed to deploy").
- [ ] **Step 3: Verify live:** `curl -sI https://tasks.iter.ae/` → `200`, `content-type: text/html`; in a browser: sign in as ben@missionctrl.dev, see the `Tasks` vault, complete a test task and see it in `~/allmend/Tasks/Inbox.md` on x1c within 10 s; create one through MCP and see it in the browser. On a phone: same sign-in over HTTPS.
- [ ] **Step 4: Commit** the infra change (`feat(scape): allmend web app at tasks.iter.ae`) and fast-forward local `main`.
