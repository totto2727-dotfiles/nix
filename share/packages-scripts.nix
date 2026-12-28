{ pkgs, ... }:

let
  inherit (pkgs) writeShellScriptBin;

  # --- shared wrappers (no secrets) ---

  docker-credential-gh = writeShellScriptBin "docker-credential-gh" ''
    set -e

    cmd="$1"
    if [ "erase" = "$cmd" ]; then
      cat - >/dev/null
      exit 0
    fi
    if [ "store" = "$cmd" ]; then
      cat - >/dev/null
      exit 0
    fi
    if [ "get" != "$cmd" ]; then
      exit 1
    fi

    host="$(cat -)"
    host="''${host#https://}"
    host="''${host%/}"
    if [ "$host" != "ghcr.io" ] && [ "$host" != "docker.pkg.github.com" ]; then
      exit 1
    fi

    token="$(gh config get -h github.com oauth_token)"
    if [ -z "$token" ]; then
      exit 1
    fi

    printf '{"Username":"%s", "Secret":"%s"}\n' "$(gh config get -h github.com user)" "$token"
  '';

  # --- macos wrappers ---

  macos-monid = writeShellScriptBin "monid" ''
    set -eu
    umask 077

    # Direct https://api.monid.ai access (auth-proxy replaces Authorization with MONID_API_KEY).
    # Ephemeral dummy config satisfies monid-cli's local non-empty key check.
    config_root="$(${pkgs.coreutils}/bin/mktemp -d "''${TMPDIR:-/tmp}/monid-warp.XXXXXX")"
    trap '${pkgs.coreutils}/bin/rm -rf -- "$config_root"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM

    export XDG_CONFIG_HOME="$config_root"
    ${pkgs.coreutils}/bin/mkdir -p "$XDG_CONFIG_HOME/monid"
    ${pkgs.jq}/bin/jq -n '{active_key: "warp", last_update_check: (now | todate)}' > "$XDG_CONFIG_HOME/monid/config.yaml"
    ${pkgs.jq}/bin/jq -n '{keys: {warp: {key: "warp-auth-proxy-dummy", prefix: "warp", added_at: (now | todate)}}}' > "$XDG_CONFIG_HOME/monid/credentials.yaml"

    ${pkgs.monid}/bin/monid "$@"
  '';

in
{
  macos = [
    macos-monid
    docker-credential-gh
  ];

  macos-work = [
    docker-credential-gh
  ];
}
