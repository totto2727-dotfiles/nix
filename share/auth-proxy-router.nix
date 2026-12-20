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
  ];

  proxyUrl = "http://${cfg.listenAddress}:${toString cfg.listenPort}";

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

  wrapper = pkgs.writeShellScriptBin "with-auth-proxy" ''
    set -eu

    proxy_url=${lib.escapeShellArg proxyUrl}
    ca_bundle=${lib.escapeShellArg cfg.caBundlePath}
    no_proxy_val="localhost,127.0.0.1,::1"

    if [ "''${1:-}" = "--env" ]; then
      printf 'export HTTP_PROXY=%s\n' "$proxy_url"
      printf 'export HTTPS_PROXY=%s\n' "$proxy_url"
      printf 'export http_proxy=%s\n' "$proxy_url"
      printf 'export https_proxy=%s\n' "$proxy_url"
      printf 'export NO_PROXY=%s\n' "$no_proxy_val"
      printf 'export no_proxy=%s\n' "$no_proxy_val"
      if [ -f "$ca_bundle" ]; then
        printf 'export SSL_CERT_FILE=%s\n' "$ca_bundle"
        printf 'export NIX_SSL_CERT_FILE=%s\n' "$ca_bundle"
        printf 'export NODE_EXTRA_CA_CERTS=%s\n' "$ca_bundle"
        printf 'export CURL_CA_BUNDLE=%s\n' "$ca_bundle"
        printf 'export REQUESTS_CA_BUNDLE=%s\n' "$ca_bundle"
      fi
      exit 0
    fi

    if [ "$#" -eq 0 ]; then
      echo "usage: with-auth-proxy [--env | <command> [args...]]" >&2
      exit 2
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

    exec "$@"
  '';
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
    home.packages = lib.optional cfg.enableWrapper wrapper;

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
