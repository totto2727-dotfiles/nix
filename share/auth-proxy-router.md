# Local auth-proxy domain-routing HTTP proxy

`share/auth-proxy-router.nix` is a Home Manager module that runs a local `sing-box` HTTP (`CONNECT` passthrough, no TLS termination) proxy on `127.0.0.1:18080`.

## Routing behavior

Only the following 11 hosts on port `443` are forwarded to the upstream local SOCKS5 proxy (passing the domain name via SOCKS5 without local DNS resolution):

- `github.com`
- `api.github.com`
- `uploads.github.com`
- `browser-api.totto2727.dev`
- `context7.com`
- `mcp.context7.com`
- `api.monid.ai`
- `projektor-api.totto2727.dev`
- `fatedb-api.totto2727.dev`
- `nix-cache-api.totto2727.dev`
- `git-sign-api.totto2727.dev`

All other hosts and ports are routed `direct`.

## Platform services

- **macOS (`macos/flake.nix`)**: Enabled by default as `launchd.agents.auth-proxy-router` with `listenPort = 18080` and `upstreamSocksPort = 10800` (SSH `-D` tunnel to Guest Linux).
- **Linux (guest Linux / Home Manager)**: Import `share/auth-proxy-router.nix` in Home Manager and enable `services.auth-proxy-router` with the guest upstream port (for example `upstreamSocksPort = 40000`). This configures `systemd.user.services.auth-proxy-router`.

The module does not set macOS system proxy settings, `launchctl setenv`, or `home.sessionVariables`, so normal human browsers and shells remain unaffected.

## Using with Orca, Antigravity, and CLIs on macOS

The module installs an opt-in wrapper command `with-auth-proxy` that sets:

- `HTTP_PROXY` / `HTTPS_PROXY` / `http_proxy` / `https_proxy` = `http://127.0.0.1:18080`
- `NO_PROXY` / `no_proxy` = `localhost,127.0.0.1,::1`
- When `~/.local/share/ai-auth-proxy/ca-bundle.pem` exists:
  - `SSL_CERT_FILE`
  - `NIX_SSL_CERT_FILE`
  - `NODE_EXTRA_CA_CERTS`
  - `CURL_CA_BUNDLE`
  - `REQUESTS_CA_BUNDLE`

Usage patterns (pass `--git-sign` or `--no-git-sign` before `--env` or `<command> [args...]` to override `services.auth-proxy-router.gitSign.enable` per invocation):

- Run a single CLI command through the router:
  ```bash
  with-auth-proxy gh api user
  with-auth-proxy monid ...
  ```
- Opt in for an agent-only shell session:
  ```bash
  eval "$(with-auth-proxy --env)"
  ```
- Launch Orca or Antigravity with scoped proxy settings (note that `open -a` does not pass caller environment variables to GUI apps, so invoke the app binary directly or configure the variables above inside Orca's per-workspace / agent environment):
  ```bash
  with-auth-proxy /Applications/Orca.app/Contents/MacOS/Orca
  ```

## Private Nix binary cache (`nix-cache-api.totto2727.dev`)

When `services.auth-proxy-router.nixCacheProxy.enable = true` (enabled in `macos/flake.nix`), Home Manager also runs a loopback-only Caddy reverse proxy (`launchd.agents.nix-cache-proxy` on macOS, `systemd.user.services.nix-cache-proxy` on Linux):

- Listens only on `127.0.0.1:18081` (`bind 127.0.0.1`, `admin off`, `auto_https off`).
- Allows only `GET`, `HEAD`, and `PUT` (all other methods return `405`).
- Forwards to `https://nix-cache-api.totto2727.dev` through `http://127.0.0.1:18080` and verifies upstream TLS against `caBundlePath` (`~/.local/share/ai-auth-proxy/ca-bundle.pem`).

### Why a loopback reverse proxy for Determinate Nix on macOS

Determinate Nix's `determinate-nixd` (`nix-daemon`) cannot safely route only `nix-cache-api.totto2727.dev` through `127.0.0.1:18080`:

- Nix HTTP binary caches have no per-substituter proxy or CA option; `libcurl` `NO_PROXY` is an exclusion list, so setting `HTTPS_PROXY` on `determinate-nixd` risks breaking non-excluded HTTPS fetches whenever `sing-box` is down.
- `/etc/nix/nix.conf` includes `nix.custom.conf` before setting `ssl-cert-file = /etc/nix/macos-keychain.crt`, and `/Library/LaunchDaemons/systems.determinate.nix-daemon.plist` is managed by `determinate-nixd upgrade`. Trusting the gateway CA in macOS System Keychain would pollute global browsers and apps.

Pointing `extra-substituters` at `http://127.0.0.1:18081?priority=50` keeps `cache.nixos.org`, `determinate-nixd`, and macOS Keychain untouched. If the proxy or SSH tunnel is down, Nix skips the loopback substituter and falls back to `cache.nixos.org` or local builds. NAR integrity is still verified by Nix via `extra-trusted-public-keys`.

### READ (`nix build`)

`macos/flake.nix` sets `nixCachePublicKey` and manages `/etc/nix/nix.custom.conf` with:

```ini
extra-substituters = http://127.0.0.1:18081?priority=50
extra-trusted-public-keys = nix-cache-api.totto2727.dev-1:bco+oOXwgurv+5TXGTPIav32rzxlDYyr6Xa5tCUurJM=
fallback = true
connect-timeout = 5
```

On the first rebuild, if `/etc/nix/nix.custom.conf` already exists as an unmanaged file from `nix-installer`, move it aside once before running `just rebuild-macos`.

### WRITE (`nix-cache-push`)

Use `nix-cache-push` (installed by `share/auth-proxy-router.nix` when `services.auth-proxy-router.enable = true`) to push store paths without re-uploading upstream nixpkgs artifacts.

`nix-cache-push` builds non-existing local installables with `nix build --no-link` (unless `--from` or `--no-build` is set), queries the runtime closure with `nix path-info --recursive --json`, automatically excludes every store path signed by `cache.nixos.org-1:`, deduplicates and sorts the remaining paths, and uploads them in batches (`--batch-size`, default `200`) with `nix copy --no-recursive`.

Destination resolution checks `--to <url>`, then `NIX_CACHE_PUSH_URL`, then the configured default (`http://127.0.0.1:18081` when `nixCacheProxy.enable = true`, or `https://nix-cache-api.totto2727.dev` when `nixCacheProxy.enable = false`). When `nixCacheProxy.enable = false`, `enableWrapper = true`, the destination is `https://...`, and `HTTPS_PROXY` / `HTTP_PROXY` are unset, `nix-cache-push` automatically wraps `nix copy` with `with-auth-proxy --no-git-sign`. If the destination URL does not already specify `compression=`, `--compression` (default `zstd`) is merged into its query string.

```bash
# Build (if needed) and push a local installable
nix-cache-push .#tky

# Push an existing store path without rebuilding
nix-cache-push /nix/store/<hash>-<name>

# Preview the filtered upload list without copying
nix-cache-push --dry-run .#tky

# Push a closure built on a remote Linux host
nix-cache-push --from ssh-ng://100.96.0.4 /nix/store/<hash>-<name>

# Run on any Nix machine without installing the Home Manager module
nix run github:totto2727-dotfiles/nix#nix-cache-push -- --to https://nix-cache-api.totto2727.dev .#tky
```

For raw single-path pushes without closure filtering, you can still invoke `with-auth-proxy nix copy --to 'https://nix-cache-api.totto2727.dev?compression=zstd' <store-path>` directly.

## Git commit and tag signing (`git-sign-api.totto2727.dev`)

When `services.auth-proxy-router.enable = true`, the module installs `auth-proxy-git-sign` without modifying `share/git.nix` or normal human GPG signing in non-`with-auth-proxy` shells.

### Client shim (`auth-proxy-git-sign`)

`auth-proxy-git-sign` acts as a drop-in `gpg.ssh.program` shim:

- Intercepts only invocations where `-Y` is followed by `sign`. All other `ssh-keygen` subcommands (`verify`, `find-principals`, `check-novalidate`, etc.) pass through directly to OpenSSH `ssh-keygen`.
- Extracts `-n <namespace>` (default `git`) and the payload file path (last positional argument).
- Sends `POST` with `Content-Type: application/octet-stream` and `X-Git-Sign-Namespace: <namespace>` using `curl --silent --show-error --fail-with-body --connect-timeout 5 --max-time 15` to `AUTH_PROXY_GIT_SIGN_URL` (override for testing) or `services.auth-proxy-router.gitSign.endpointUrl`.
- Respects existing `HTTP_PROXY` / `http_proxy`, `HTTPS_PROXY` / `https_proxy`, `NO_PROXY` / `no_proxy`, and `CURL_CA_BUNDLE` variables, defaulting to the router proxy URL, `localhost,127.0.0.1,::1`, and `caBundlePath` (when present) if unset.
- Writes the returned signature atomically (temp file in the payload directory, then `mv`) to `<payload_file>.sig`. On HTTP or empty-body errors, it prints the response/error to stderr, removes the temp file, does not create `.sig`, and exits non-zero.

### `with-auth-proxy` Git signing defaults, idempotency, and `--no-git-sign`

`services.auth-proxy-router.gitSign.enable` defaults to `true`, so `with-auth-proxy` injects the following runtime Git config pairs via `GIT_CONFIG_COUNT` / `GIT_CONFIG_KEY_*` / `GIT_CONFIG_VALUE_*` automatically without requiring `--git-sign` on every call. Outside `with-auth-proxy`, normal human shells keep `share/git.nix` untouched.

- `commit.gpgsign=true`
- `tag.gpgsign=true`
- `gpg.format=ssh`
- `gpg.ssh.program=<auth-proxy-git-sign store path>`
- `user.signingkey=<services.auth-proxy-router.gitSign.signingKey>`
- `user.name=<services.auth-proxy-router.gitSign.userName>`
- `user.email=<services.auth-proxy-router.gitSign.userEmail>`

To stay idempotent across repeated `eval "$(with-auth-proxy --env)"` calls and nested `with-auth-proxy` invocations, `with-auth-proxy` records its injected slice in `WITH_AUTH_PROXY_GIT_SIGN_START` and `WITH_AUTH_PROXY_GIT_SIGN_COUNT` (validated against `GIT_CONFIG_COUNT` and the managed key list/bounds):

- Before applying (or suppressing) Git signing overrides, it strips any previously validated `with-auth-proxy` slice while preserving all non-managed caller `GIT_CONFIG_KEY_*` / `GIT_CONFIG_VALUE_*` entries in order (compacting trailing indices as needed).
- When signing is enabled (`gitSign.enable = true` or `--git-sign`), it re-appends the 7 managed entries once, updates `GIT_CONFIG_COUNT` and both marker variables, and unsets any stale trailing `GIT_CONFIG_KEY_*` / `GIT_CONFIG_VALUE_*` indices above the new count. Running `eval "$(with-auth-proxy --env)"` twice or nesting `with-auth-proxy with-auth-proxy ...` keeps `GIT_CONFIG_COUNT` at `7` (or `caller_entries + 7`).
- When signing is disabled (`--no-git-sign` or `gitSign.enable = false`), it strips any previously injected slice, compacts remaining caller entries, updates or unsets `GIT_CONFIG_COUNT` (if 0 entries remain), and unsets stale indices and both marker variables in both direct command mode and `--env` mode.
- Explicit Git CLI flags such as `git -c commit.gpgsign=false commit` still override `GIT_CONFIG_*` for that command.

Usage examples:

```bash
# Sign a commit via the remote signing API (gitSign.enable defaults to true)
with-auth-proxy git commit -m "chore: example"

# Export proxy and Git signing variables for an agent shell (idempotent if re-run)
eval "$(with-auth-proxy --env)"

# Opt out for a single command or strip an already-exported slice
with-auth-proxy --no-git-sign git commit -m "chore: example"
eval "$(with-auth-proxy --no-git-sign --env)"

# Override commit signing for a single Git invocation inside with-auth-proxy
with-auth-proxy git -c commit.gpgsign=false commit -m "chore: unsigned override"
```

### Module options (`services.auth-proxy-router.gitSign`)

- `enable` (`bool`, default `true`): Default for `with-auth-proxy`. **Deployment order:** deploy the `auth-proxy-git-sign` Worker and Cloudflare Gateway Forward policy for `git-sign-api.totto2727.dev` before applying this configuration (or temporarily set `enable = false` until ready).
- `endpointUrl` (`str`, default `"https://git-sign-api.totto2727.dev/sign"`): Remote signing endpoint URL.
- `userName` (`str`, default `"totto2727-ai"`): Injected `user.name`.
- `userEmail` (`str`, default `"2000.0727.hayato+ai@gmail.com"`): Injected `user.email`.
- `signingKey` (`str`, default `"key::ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ7Fv3o4FFRYJVACwWXCQCEoE2/1y06qlBY9CEdjeFPW auth-proxy-git-sign"`): Injected `user.signingkey` (production `totto2727-ai` signing key, fingerprint `SHA256:6O2QCl8NqKe8LKXzUi0bHOfjH0JnR07dEGnp0pwXfnI`).
