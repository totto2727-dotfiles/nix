{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.auth-proxy-router;

  defaultRoutedDomains = [
    "github.com"
    "api.github.com"
    "uploads.github.com"
    "browser-api.totto2727.dev"
    "context7.com"
    "mcp.context7.com"
    "api.monid.ai"
    "projektor-api.totto2727.dev"
    "fatedb-api.totto2727.dev"
    "nix-cache-api.totto2727.dev"
    "git-sign-api.totto2727.dev"
  ];

  proxyUrl = "http://${cfg.listenAddress}:${toString cfg.listenPort}";
  noProxyVal = "localhost,127.0.0.1,::1";

  singBoxConfig = {
    log = {
      level = cfg.logLevel;
      timestamp = false;
    };
    inbounds = [
      {
        type = "http";
        tag = "http-in";
        listen = cfg.listenAddress;
        listen_port = cfg.listenPort;
      }
    ];
    outbounds = [
      {
        type = "socks";
        tag = "auth-proxy";
        server = cfg.upstreamSocksAddress;
        server_port = cfg.upstreamSocksPort;
        version = "5";
      }
      {
        type = "direct";
        tag = "direct";
      }
    ];
    route = {
      rules = [
        {
          domain = cfg.routedDomains;
          port = cfg.routedPorts;
          outbound = "auth-proxy";
        }
      ];
      final = "direct";
    };
  };

  configFile = pkgs.writeTextFile {
    name = "auth-proxy-router-config.json";
    text = builtins.toJSON singBoxConfig;
    checkPhase = ''
      ${lib.getExe cfg.package} check -c "$target"
    '';
  };

  caddyLogLevel = if cfg.logLevel == "trace" then "DEBUG" else lib.toUpper cfg.logLevel;

  nixCacheCaddyfile = pkgs.writeTextFile {
    name = "nix-cache-proxy.Caddyfile";
    text = ''
      {
        admin off
        auto_https off
        persist_config off
        log {
          level ${caddyLogLevel}
        }
      }

      http://${cfg.nixCacheProxy.listenAddress}:${toString cfg.nixCacheProxy.listenPort} {
        bind ${cfg.nixCacheProxy.listenAddress}
        @allowed method GET HEAD PUT
        handle @allowed {
          reverse_proxy https://${cfg.nixCacheProxy.upstreamHost} {
            transport http {
              network_proxy url ${proxyUrl}
              tls_trust_pool file ${cfg.caBundlePath}
            }
          }
        }
        handle {
          respond 405
        }
      }
    '';
    checkPhase = ''
      ${lib.getExe cfg.nixCacheProxy.package} adapt --config "$target" --adapter caddyfile >/dev/null
    '';
  };

  gitSignShim = pkgs.writeShellScriptBin "auth-proxy-git-sign" ''
    set -eu

    orig_args=("$@")

    exec_ssh_keygen() {
      if [ "''${#orig_args[@]}" -eq 0 ]; then
        exec ${pkgs.openssh}/bin/ssh-keygen
      fi
      exec ${pkgs.openssh}/bin/ssh-keygen "''${orig_args[@]}"
    }

    action=""
    namespace="git"
    payload_file=""

    while [ "$#" -gt 0 ]; do
      case "$1" in
        --)
          shift
          while [ "$#" -gt 0 ]; do
            payload_file="$1"
            shift
          done
          break
          ;;
        -Y)
          if [ "$#" -lt 2 ]; then
            exec_ssh_keygen
          fi
          action="$2"
          shift 2
          ;;
        -Y*)
          action="''${1#-Y}"
          shift
          ;;
        -n)
          if [ "$#" -lt 2 ]; then
            exec_ssh_keygen
          fi
          namespace="$2"
          shift 2
          ;;
        -n*)
          namespace="''${1#-n}"
          shift
          ;;
        -f|-O|-I|-r|-s|-P)
          if [ "$#" -lt 2 ]; then
            exec_ssh_keygen
          fi
          shift 2
          ;;
        -f*|-O*|-I*|-r*|-s*|-P*)
          shift
          ;;
        -*)
          shift
          ;;
        *)
          payload_file="$1"
          shift
          ;;
      esac
    done

    if [ "$action" != "sign" ]; then
      exec_ssh_keygen
    fi

    if [ -z "$payload_file" ] || [ ! -r "$payload_file" ]; then
      printf 'auth-proxy-git-sign: payload file is missing or unreadable: %s\n' "$payload_file" >&2
      exit 1
    fi

    proxy_url=${lib.escapeShellArg proxyUrl}
    ca_bundle=${lib.escapeShellArg cfg.caBundlePath}
    no_proxy_val=${lib.escapeShellArg noProxyVal}
    default_endpoint_url=${lib.escapeShellArg cfg.gitSign.endpointUrl}
    endpoint_url="''${AUTH_PROXY_GIT_SIGN_URL:-$default_endpoint_url}"

    if [ -z "''${HTTP_PROXY+x}" ] && [ -z "''${http_proxy+x}" ]; then
      export HTTP_PROXY="$proxy_url"
    fi
    if [ -z "''${HTTPS_PROXY+x}" ] && [ -z "''${https_proxy+x}" ]; then
      export HTTPS_PROXY="$proxy_url"
    fi
    if [ -z "''${NO_PROXY+x}" ] && [ -z "''${no_proxy+x}" ]; then
      export NO_PROXY="$no_proxy_val"
    fi
    if [ -z "''${CURL_CA_BUNDLE+x}" ] && [ -f "$ca_bundle" ]; then
      export CURL_CA_BUNDLE="$ca_bundle"
    fi

    payload_dir="$(${pkgs.coreutils}/bin/dirname -- "$payload_file")"
    tmp_sig="$(${pkgs.coreutils}/bin/mktemp "$payload_dir/.auth-proxy-git-sign.XXXXXX")"

    cleanup() {
      ${pkgs.coreutils}/bin/rm -f -- "$tmp_sig"
    }
    trap cleanup EXIT HUP INT TERM

    rc=0
    ${pkgs.curl}/bin/curl \
      --silent \
      --show-error \
      --fail-with-body \
      --connect-timeout 5 \
      --max-time 15 \
      -X POST \
      -H "Content-Type: application/octet-stream" \
      -H "X-Git-Sign-Namespace: $namespace" \
      --data-binary "@$payload_file" \
      -o "$tmp_sig" \
      "$endpoint_url" || rc=$?

    if [ "$rc" -ne 0 ]; then
      if [ -s "$tmp_sig" ]; then
        ${pkgs.coreutils}/bin/cat -- "$tmp_sig" >&2
        printf '\n' >&2
      fi
      exit "$rc"
    fi

    if [ ! -s "$tmp_sig" ]; then
      printf 'auth-proxy-git-sign: empty signature response from %s\n' "$endpoint_url" >&2
      exit 1
    fi

    ${pkgs.coreutils}/bin/mv -f -- "$tmp_sig" "''${payload_file}.sig"
    trap - EXIT HUP INT TERM
  '';

  gitSignEntries = [
    {
      key = "commit.gpgsign";
      value = "true";
    }
    {
      key = "tag.gpgsign";
      value = "true";
    }
    {
      key = "gpg.format";
      value = "ssh";
    }
    {
      key = "gpg.ssh.program";
      value = "${gitSignShim}/bin/auth-proxy-git-sign";
    }
    {
      key = "user.signingkey";
      value = cfg.gitSign.signingKey;
    }
    {
      key = "user.name";
      value = cfg.gitSign.userName;
    }
    {
      key = "user.email";
      value = cfg.gitSign.userEmail;
    }
  ];

  gitSignEntryCount = builtins.length gitSignEntries;

  managedKeyList = lib.concatMapStringsSep " " (entry: lib.escapeShellArg entry.key) gitSignEntries;

  gitSignEnvLines = lib.concatStrings (
    lib.imap0 (i: entry: ''
      printf 'export GIT_CONFIG_KEY_%d=%s\n' "$((base_count + ${toString i}))" ${lib.escapeShellArg (lib.escapeShellArg entry.key)}
      printf 'export GIT_CONFIG_VALUE_%d=%s\n' "$((base_count + ${toString i}))" ${lib.escapeShellArg (lib.escapeShellArg entry.value)}
    '') gitSignEntries
  );

  gitSignExportLines = lib.concatStrings (
    lib.imap0 (i: entry: ''
      export "GIT_CONFIG_KEY_$((base_count + ${toString i}))"=${lib.escapeShellArg entry.key}
      export "GIT_CONFIG_VALUE_$((base_count + ${toString i}))"=${lib.escapeShellArg entry.value}
    '') gitSignEntries
  );

  wrapper = pkgs.writeShellScriptBin "with-auth-proxy" ''
    set -eu

    proxy_url=${lib.escapeShellArg proxyUrl}
    ca_bundle=${lib.escapeShellArg cfg.caBundlePath}
    no_proxy_val=${lib.escapeShellArg noProxyVal}
    git_sign_enabled=${if cfg.gitSign.enable then "1" else "0"}
    managed_keys=(${managedKeyList})
    managed_count=${toString gitSignEntryCount}
    env_mode=0

    usage() {
      echo "usage: with-auth-proxy [--git-sign | --no-git-sign] (--env | <command> [args...])" >&2
      exit 2
    }

    is_uint() {
      case "$1" in
        "" | *[!0-9]*)
          return 1
          ;;
        *)
          return 0
          ;;
      esac
    }

    shell_quote() {
      local rest="$1"
      local out=""
      local sq="'"
      local esc="$sq\\$sq$sq"
      while [[ "$rest" == *"$sq"* ]]; do
        out+="''${rest%%"$sq"*}$esc"
        rest="''${rest#*"$sq"}"
      done
      printf "%s%s%s%s" "$sq" "$out" "$rest" "$sq"
    }

    has_markers=0
    if [ -n "''${WITH_AUTH_PROXY_GIT_SIGN_START+x}" ] || [ -n "''${WITH_AUTH_PROXY_GIT_SIGN_COUNT+x}" ]; then
      has_markers=1
    fi

    prepare_git_config_slice() {
      raw_count="''${GIT_CONFIG_COUNT:-}"
      if [ -z "$raw_count" ]; then
        old_count=0
      elif is_uint "$raw_count"; then
        old_count=$((10#$raw_count))
      else
        printf 'with-auth-proxy: invalid GIT_CONFIG_COUNT: %s\n' "$raw_count" >&2
        exit 1
      fi

      valid_slice=0
      slice_start=0
      slice_count=0
      preserved_count=$old_count

      if [ -n "''${WITH_AUTH_PROXY_GIT_SIGN_START+x}" ] && [ -n "''${WITH_AUTH_PROXY_GIT_SIGN_COUNT+x}" ]; then
        cand_start_raw="$WITH_AUTH_PROXY_GIT_SIGN_START"
        cand_count_raw="$WITH_AUTH_PROXY_GIT_SIGN_COUNT"
        if is_uint "$cand_start_raw" && is_uint "$cand_count_raw"; then
          cand_start=$((10#$cand_start_raw))
          cand_count=$((10#$cand_count_raw))
          if [ "$cand_count" -eq "$managed_count" ] && [ "$((cand_start + cand_count))" -le "$old_count" ]; then
            all_match=1
            k=0
            while [ "$k" -lt "$cand_count" ]; do
              idx=$((cand_start + k))
              key_var="GIT_CONFIG_KEY_$idx"
              val_var="GIT_CONFIG_VALUE_$idx"
              if [ -z "''${!key_var+x}" ] || [ -z "''${!val_var+x}" ] || [ "''${!key_var}" != "''${managed_keys[$k]}" ]; then
                all_match=0
                break
              fi
              k=$((k + 1))
            done
            if [ "$all_match" -eq 1 ]; then
              valid_slice=1
              slice_start=$cand_start
              slice_count=$cand_count
            fi
          fi
        fi
      fi

      shifted_dsts=()
      shifted_has_key=()
      shifted_keys=()
      shifted_has_val=()
      shifted_vals=()
      if [ "$valid_slice" -eq 1 ]; then
        preserved_count=$((old_count - slice_count))
        src=$((slice_start + slice_count))
        while [ "$src" -lt "$old_count" ]; do
          dst=$((src - slice_count))
          key_var="GIT_CONFIG_KEY_$src"
          val_var="GIT_CONFIG_VALUE_$src"
          shifted_dsts+=("$dst")
          if [ -n "''${!key_var+x}" ]; then
            shifted_has_key+=(1)
            shifted_keys+=("''${!key_var}")
          else
            shifted_has_key+=(0)
            shifted_keys+=("")
          fi
          if [ -n "''${!val_var+x}" ]; then
            shifted_has_val+=(1)
            shifted_vals+=("''${!val_var}")
          else
            shifted_has_val+=(0)
            shifted_vals+=("")
          fi
          src=$((src + 1))
        done
      fi
    }

    while [ "$#" -gt 0 ]; do
      case "$1" in
        --git-sign)
          git_sign_enabled=1
          shift
          ;;
        --no-git-sign)
          git_sign_enabled=0
          shift
          ;;
        --env)
          env_mode=1
          shift
          ;;
        --)
          shift
          break
          ;;
        *)
          break
          ;;
      esac
    done

    if [ "$env_mode" -eq 1 ]; then
      if [ "$#" -ne 0 ]; then
        usage
      fi
      printf 'export HTTP_PROXY=%s\n' ${lib.escapeShellArg (lib.escapeShellArg proxyUrl)}
      printf 'export HTTPS_PROXY=%s\n' ${lib.escapeShellArg (lib.escapeShellArg proxyUrl)}
      printf 'export http_proxy=%s\n' ${lib.escapeShellArg (lib.escapeShellArg proxyUrl)}
      printf 'export https_proxy=%s\n' ${lib.escapeShellArg (lib.escapeShellArg proxyUrl)}
      printf 'export NO_PROXY=%s\n' ${lib.escapeShellArg (lib.escapeShellArg noProxyVal)}
      printf 'export no_proxy=%s\n' ${lib.escapeShellArg (lib.escapeShellArg noProxyVal)}
      if [ -f "$ca_bundle" ]; then
        printf 'export SSL_CERT_FILE=%s\n' ${lib.escapeShellArg (lib.escapeShellArg cfg.caBundlePath)}
        printf 'export NIX_SSL_CERT_FILE=%s\n' ${lib.escapeShellArg (lib.escapeShellArg cfg.caBundlePath)}
        printf 'export NODE_EXTRA_CA_CERTS=%s\n' ${lib.escapeShellArg (lib.escapeShellArg cfg.caBundlePath)}
        printf 'export CURL_CA_BUNDLE=%s\n' ${lib.escapeShellArg (lib.escapeShellArg cfg.caBundlePath)}
        printf 'export REQUESTS_CA_BUNDLE=%s\n' ${lib.escapeShellArg (lib.escapeShellArg cfg.caBundlePath)}
      fi
      if [ "$git_sign_enabled" -eq 1 ] || [ "$has_markers" -eq 1 ]; then
        prepare_git_config_slice
        i=0
        while [ "$i" -lt "''${#shifted_dsts[@]}" ]; do
          dst="''${shifted_dsts[$i]}"
          if [ "''${shifted_has_key[$i]}" -eq 1 ]; then
            printf 'export GIT_CONFIG_KEY_%d=%s\n' "$dst" "$(shell_quote "''${shifted_keys[$i]}")"
          else
            printf 'unset GIT_CONFIG_KEY_%d\n' "$dst"
          fi
          if [ "''${shifted_has_val[$i]}" -eq 1 ]; then
            printf 'export GIT_CONFIG_VALUE_%d=%s\n' "$dst" "$(shell_quote "''${shifted_vals[$i]}")"
          else
            printf 'unset GIT_CONFIG_VALUE_%d\n' "$dst"
          fi
          i=$((i + 1))
        done
        if [ "$git_sign_enabled" -eq 1 ]; then
          base_count=$preserved_count
          new_count=$((base_count + managed_count))
          ${gitSignEnvLines}
          printf 'export GIT_CONFIG_COUNT=%d\n' "$new_count"
          printf 'export WITH_AUTH_PROXY_GIT_SIGN_START=%d\n' "$base_count"
          printf 'export WITH_AUTH_PROXY_GIT_SIGN_COUNT=%d\n' "$managed_count"
        else
          new_count=$preserved_count
          if [ "$valid_slice" -eq 1 ]; then
            if [ "$new_count" -gt 0 ]; then
              printf 'export GIT_CONFIG_COUNT=%d\n' "$new_count"
            else
              printf 'unset GIT_CONFIG_COUNT\n'
            fi
          fi
          printf 'unset WITH_AUTH_PROXY_GIT_SIGN_START WITH_AUTH_PROXY_GIT_SIGN_COUNT\n'
        fi
        idx=$new_count
        while [ "$idx" -lt "$old_count" ]; do
          printf 'unset GIT_CONFIG_KEY_%d GIT_CONFIG_VALUE_%d\n' "$idx" "$idx"
          idx=$((idx + 1))
        done
      fi
      exit 0
    fi

    if [ "$#" -eq 0 ]; then
      usage
    fi

    export HTTP_PROXY="$proxy_url"
    export HTTPS_PROXY="$proxy_url"
    export http_proxy="$proxy_url"
    export https_proxy="$proxy_url"
    export NO_PROXY="$no_proxy_val"
    export no_proxy="$no_proxy_val"

    if [ -f "$ca_bundle" ]; then
      export SSL_CERT_FILE="$ca_bundle"
      export NIX_SSL_CERT_FILE="$ca_bundle"
      export NODE_EXTRA_CA_CERTS="$ca_bundle"
      export CURL_CA_BUNDLE="$ca_bundle"
      export REQUESTS_CA_BUNDLE="$ca_bundle"
    fi

    if [ "$git_sign_enabled" -eq 1 ] || [ "$has_markers" -eq 1 ]; then
      prepare_git_config_slice
      i=0
      while [ "$i" -lt "''${#shifted_dsts[@]}" ]; do
        dst="''${shifted_dsts[$i]}"
        if [ "''${shifted_has_key[$i]}" -eq 1 ]; then
          export "GIT_CONFIG_KEY_$dst=''${shifted_keys[$i]}"
        else
          unset "GIT_CONFIG_KEY_$dst"
        fi
        if [ "''${shifted_has_val[$i]}" -eq 1 ]; then
          export "GIT_CONFIG_VALUE_$dst=''${shifted_vals[$i]}"
        else
          unset "GIT_CONFIG_VALUE_$dst"
        fi
        i=$((i + 1))
      done
      if [ "$git_sign_enabled" -eq 1 ]; then
        base_count=$preserved_count
        new_count=$((base_count + managed_count))
        ${gitSignExportLines}
        export GIT_CONFIG_COUNT="$new_count"
        export WITH_AUTH_PROXY_GIT_SIGN_START="$base_count"
        export WITH_AUTH_PROXY_GIT_SIGN_COUNT="$managed_count"
      else
        new_count=$preserved_count
        if [ "$valid_slice" -eq 1 ]; then
          if [ "$new_count" -gt 0 ]; then
            export GIT_CONFIG_COUNT="$new_count"
          else
            unset GIT_CONFIG_COUNT
          fi
        fi
        unset WITH_AUTH_PROXY_GIT_SIGN_START WITH_AUTH_PROXY_GIT_SIGN_COUNT
      fi
      idx=$new_count
      while [ "$idx" -lt "$old_count" ]; do
        unset "GIT_CONFIG_KEY_$idx" "GIT_CONFIG_VALUE_$idx"
        idx=$((idx + 1))
      done
    fi

    exec "$@"
  '';

  nixCachePush = import ./nix-cache-push.nix {
    inherit pkgs;
    defaultCacheUrl =
      if cfg.nixCacheProxy.enable then
        "http://${cfg.nixCacheProxy.listenAddress}:${toString cfg.nixCacheProxy.listenPort}"
      else
        "https://${cfg.nixCacheProxy.upstreamHost}";
    defaultUseAuthProxy = !cfg.nixCacheProxy.enable && cfg.enableWrapper;
    withAuthProxyBin = if cfg.enableWrapper then "${wrapper}/bin/with-auth-proxy" else null;
  };
in
{
  options.services.auth-proxy-router = {
    enable = lib.mkEnableOption "local domain-routing HTTP proxy for auth-proxy hosts";

    package = lib.mkPackageOption pkgs "sing-box" { };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Loopback address on which the local HTTP routing proxy listens.";
    };

    listenPort = lib.mkOption {
      type = lib.types.port;
      default = 18080;
      description = "Port on which the local HTTP routing proxy listens.";
    };

    upstreamSocksAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Upstream local SOCKS5 proxy address for routed auth-proxy hosts.";
    };

    upstreamSocksPort = lib.mkOption {
      type = lib.types.port;
      default = 10800;
      description = "Upstream local SOCKS5 proxy port (e.g. 10800 on macOS host, 40000 on guest Linux).";
    };

    routedDomains = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = defaultRoutedDomains;
      description = "Exact hostnames routed to the upstream SOCKS5 proxy.";
    };

    routedPorts = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = [ 443 ];
      description = "Destination ports matched together with routedDomains.";
    };

    logLevel = lib.mkOption {
      type = lib.types.enum [
        "trace"
        "debug"
        "info"
        "warn"
        "error"
        "fatal"
        "panic"
      ];
      default = "warn";
      description = "sing-box log level.";
    };

    caBundlePath = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.local/share/ai-auth-proxy/ca-bundle.pem";
      description = "Path to the CA bundle used by the opt-in with-auth-proxy wrapper when present.";
    };

    enableWrapper = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Install the opt-in with-auth-proxy wrapper command without modifying global environment variables.";
    };

    gitSign = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Inject Git commit and tag SSH signing config via auth-proxy-git-sign in with-auth-proxy by default.";
      };

      endpointUrl = lib.mkOption {
        type = lib.types.str;
        default = "https://git-sign-api.totto2727.dev/sign";
        description = "HTTPS endpoint URL used by auth-proxy-git-sign to sign Git payloads.";
      };

      userName = lib.mkOption {
        type = lib.types.str;
        default = "totto2727-ai";
        description = "Git user.name injected when Git signing is enabled in with-auth-proxy.";
      };

      userEmail = lib.mkOption {
        type = lib.types.str;
        default = "2000.0727.hayato+ai@gmail.com";
        description = "Git user.email injected when Git signing is enabled in with-auth-proxy.";
      };

      signingKey = lib.mkOption {
        type = lib.types.str;
        default = "key::ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ7Fv3o4FFRYJVACwWXCQCEoE2/1y06qlBY9CEdjeFPW auth-proxy-git-sign";
        description = "SSH public key (with key:: prefix) injected as user.signingkey when Git signing is enabled in with-auth-proxy.";
      };
    };

    nixCacheProxy = {
      enable = lib.mkEnableOption "loopback HTTP reverse proxy for the private Nix binary cache";

      package = lib.mkPackageOption pkgs "caddy" { };

      listenAddress = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "Loopback address on which the private Nix cache reverse proxy listens.";
      };

      listenPort = lib.mkOption {
        type = lib.types.port;
        default = 18081;
        description = "Port on which the private Nix cache reverse proxy listens.";
      };

      upstreamHost = lib.mkOption {
        type = lib.types.str;
        default = "nix-cache-api.totto2727.dev";
        description = "Upstream HTTPS hostname for the private Nix binary cache.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [
      gitSignShim
      nixCachePush
    ]
    ++ lib.optional cfg.enableWrapper wrapper;

    launchd.agents.auth-proxy-router = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe cfg.package)
          "run"
          "-c"
          "${configFile}"
        ];
        RunAtLoad = true;
        KeepAlive = true;
        ProcessType = "Background";
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/auth-proxy-router.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/auth-proxy-router.err.log";
      };
    };

    launchd.agents.nix-cache-proxy =
      lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && cfg.nixCacheProxy.enable)
        {
          enable = true;
          config = {
            ProgramArguments = [
              (lib.getExe cfg.nixCacheProxy.package)
              "run"
              "--config"
              "${nixCacheCaddyfile}"
              "--adapter"
              "caddyfile"
            ];
            RunAtLoad = true;
            KeepAlive = true;
            ProcessType = "Background";
            StandardOutPath = "${config.home.homeDirectory}/Library/Logs/nix-cache-proxy.log";
            StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/nix-cache-proxy.err.log";
          };
        };

    systemd.user.services.auth-proxy-router = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
      Unit = {
        Description = "Local domain-routing HTTP proxy for auth-proxy hosts";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
      };
      Service = {
        ExecStart = "${lib.getExe cfg.package} run -c ${configFile}";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install = {
        WantedBy = [ "default.target" ];
      };
    };

    systemd.user.services.nix-cache-proxy =
      lib.mkIf (pkgs.stdenv.hostPlatform.isLinux && cfg.nixCacheProxy.enable)
        {
          Unit = {
            Description = "Loopback HTTP reverse proxy for private Nix binary cache";
            After = [
              "network-online.target"
              "auth-proxy-router.service"
            ];
            Wants = [ "auth-proxy-router.service" ];
          };
          Service = {
            ExecStart = "${lib.getExe cfg.nixCacheProxy.package} run --config ${nixCacheCaddyfile} --adapter caddyfile";
            Restart = "on-failure";
            RestartSec = 2;
          };
          Install = {
            WantedBy = [ "default.target" ];
          };
        };
  };
}
