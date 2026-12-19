# Local auth-proxy domain-routing HTTP proxy

`share/auth-proxy-router.nix` is a Home Manager module that runs a local `sing-box` HTTP (`CONNECT` passthrough, no TLS termination) proxy on `127.0.0.1:18080`.

## Routing behavior

Only the following 9 hosts on port `443` are forwarded to the upstream local SOCKS5 proxy (passing the domain name via SOCKS5 without local DNS resolution):

- `github.com`
- `api.github.com`
- `uploads.github.com`
- `browser-api.totto2727.dev`
- `context7.com`
- `mcp.context7.com`
- `api.monid.ai`
- `projektor-api.totto2727.dev`
- `fatedb-api.totto2727.dev`

All other hosts and ports are routed `direct`.

## Platform services

- **macOS (`macos/flake.nix`)**: Enabled by default as `launchd.agents.auth-proxy-router` with `listenPort = 18080` and `upstreamSocksPort = 10800` (SSH `-D` tunnel to Guest Linux).
- **Linux (`nixos/flake.nix` / guest Linux)**: Import `../share/auth-proxy-router.nix` in Home Manager and enable `services.auth-proxy-router` with the guest upstream port (for example `upstreamSocksPort = 40000`). This configures `systemd.user.services.auth-proxy-router`.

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

Usage patterns:

- Run a single CLI command through the router:
  ```bash
  with-auth-proxy gh api user
  with-auth-proxy monid ...
  with-auth-proxy oo ...
  ```
- Opt in for an agent-only shell session:
  ```bash
  eval "$(with-auth-proxy --env)"
  ```
- Launch Orca or Antigravity with scoped proxy settings (note that `open -a` does not pass caller environment variables to GUI apps, so invoke the app binary directly or configure the variables above inside Orca's per-workspace / agent environment):
  ```bash
  with-auth-proxy /Applications/Orca.app/Contents/MacOS/Orca
  ```
