{
  description = "A flake to provision my environment";

  inputs = {
    nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0.1";
    home-manager.url = "https://flakehub.com/f/nix-community/home-manager/0.1";
    nix-darwin.url = "https://flakehub.com/f/nix-darwin/nix-darwin/0.1";
    npmpkgs.url = "path:../npm-package";
    local-packages.url = "path:../share/packages";
    my.url = "path:../share/my";
    my-macos.url = "path:../share/my/macos";
  };

  outputs =
    {
      self,
      nixpkgs,
      npmpkgs,
      local-packages,
      my,
      my-macos,
      home-manager,
      nix-darwin,
    }:
    let
      hostname = "totto2727-macos";
      username = "totto2727";
      homedir = "/Users/${username}";
      stateVersion = "25.11";
      system = "aarch64-darwin";
      # Set once NIX_CACHE_SIGNING_KEY is generated to enable the loopback private Nix cache substituter.
      nixCachePublicKey = null;
      pkgs = import nixpkgs {
        inherit system;
        overlays = [
          local-packages.overlays.default
          my.overlays.default
          my-macos.overlays.default
        ];
      };
      npm = npmpkgs.lib.${pkgs.system}.npmPackage;
    in
    {
      nixpkgs.config.allowUnfree = true;
      darwinConfigurations = {
        "${hostname}" = nix-darwin.lib.darwinSystem {
          inherit system pkgs;

          modules = [
            {
              nix.enable = false;
              environment.etc."nix/nix.custom.conf" = pkgs.lib.mkIf (nixCachePublicKey != null) {
                text = ''
                  extra-substituters = http://127.0.0.1:18081?priority=50
                  extra-trusted-public-keys = ${nixCachePublicKey}
                  fallback = true
                  connect-timeout = 5
                '';
              };
            }
            home-manager.darwinModules.home-manager
            (
              (import ../share/home-manager.nix { inherit username homedir; })
              // {
                system = import ../share/darwin-system.nix { inherit username; };

                homebrew = (import ../share/homebrew.nix) // {
                  brews = (import ../share/brews.nix) ++ [
                    "incus"
                    "talosctl"
                    "pulumi"
                  ];
                  casks = (import ../share/casks.nix) ++ [
                    # Browser
                    "zen"
                    # todo remove
                    "firefox"
                    # Coding
                    "antigravity"
                    "antigravity-cli"
                    "antigravity-ide"
                    # Utility
                    "discord"
                    "thunderbird"
                    "notion-calendar"
                    "1password"
                    "raycast"
                    "cleanmymac"
                    "balenaetcher"
                    "cloudflare-warp"
                    # todo remove
                    "nordvpn"
                  ];
                  taps = (import ../share/taps.nix);
                  masApps = {
                    "Kindle" = 302584613;
                    "Mp3tag" = 1532597159;
                    "Prime Video" = 545519333;
                    "Slack for Desktop" = 803453959;
                    "Steam Link" = 1246969117;
                    "Microsoft Excel" = 462058435;
                  };
                };

                home-manager.backupFileExtension = "bak";

                home-manager.users."${username}" = {
                  imports = [
                    ../share/auth-proxy-router.nix
                  ];

                  home.stateVersion = stateVersion;

                  home.packages =
                    (import ../share/packages.nix {
                      inherit pkgs npm;
                    })
                    ++ (import ../share/packages-macos.nix { inherit pkgs; })
                    ++ (import ../share/packages-scripts.nix { inherit pkgs npm; }).macos
                    ++ (with pkgs; [
                      # glossshift
                    ]);

                  programs =
                    (import ../share/programs.nix { inherit pkgs; })
                    // (import ../share/programs-macos.nix { inherit pkgs; }).programs
                    // {
                      zsh = (import ../share/zsh.nix { inherit pkgs; }) // {
                        initContent = ''
                                      eval "$(/opt/homebrew/bin/brew shellenv)"

                                      . "$HOME/.orbstack/shell/init.zsh"
                                      . "$HOME/.config/vite-plus/env"

                          	      '';
                        shellAliases = (import ../share/shell-aliases.nix);
                      };
                    };

                  services = (import ../share/programs-macos.nix { inherit pkgs; }).services // {
                    auth-proxy-router = {
                      enable = true;
                      upstreamSocksPort = 10800;
                      nixCacheProxy.enable = true;
                    };
                  };

                  home.sessionVariables = (import ../share/session-variables.nix) // {
                    XDG_CONFIG_HOME = "${homedir}/.config/";
                  };
                  home.sessionPath = (import ../share/session-path.nix) ++ [ "$HOME/.vite-plus/bin" ];
                };
              }
            )
          ];
        };
      };
    };
}
