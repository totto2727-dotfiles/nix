{ config, pkgs, ... }: {
  imports = [
    ./hardware-configuration.nix
  ];

  system.stateVersion = "25.11";
  nixpkgs.config.allowUnfree = true;
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  nix.settings.auto-optimise-store = true;
  programs.nix-ld.enable = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "nixos";
  networking.networkmanager.enable = true;

  networking.firewall = {
    enable = true;
    allowedUDPPorts = [ 9 ];
    extraCommands = ''
      iptables -w -I nixos-fw 1 -i CloudflareWARP -s 100.96.0.1 -d 100.96.0.4 -p tcp --dport 17674 -j nixos-fw-accept
      iptables -w -I nixos-fw 1 -i CloudflareWARP -s 100.96.0.2 -d 100.96.0.4 -p tcp --dport 17674 -j nixos-fw-accept
      iptables -w -I nixos-fw 1 -i CloudflareWARP -s 100.80.2.2 -d 100.96.0.4 -p tcp --dport 17674 -j nixos-fw-accept
    '';
  };

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
  services.cloudflare-warp.enable = true;

  i18n.defaultLocale = "ja_JP.UTF-8";
  i18n.extraLocaleSettings = {
    LC_ADDRESS = "ja_JP.UTF-8";
    LC_IDENTIFICATION = "ja_JP.UTF-8";
    LC_MEASUREMENT = "ja_JP.UTF-8";
    LC_MONETARY = "ja_JP.UTF-8";
    LC_NAME = "ja_JP.UTF-8";
    LC_NUMERIC = "ja_JP.UTF-8";
    LC_PAPER = "ja_JP.UTF-8";
    LC_TELEPHONE = "ja_JP.UTF-8";
    LC_TIME = "ja_JP.UTF-8";
  };
  i18n.inputMethod = {
    type = "fcitx5";
    enable = true;
    fcitx5.waylandFrontend = true;
    fcitx5.addons = with pkgs; [
      pkgs.fcitx5-mozc
      pkgs.fcitx5-gtk
    ];
  };
  fonts = {
    packages = with pkgs; [
      ibm-plex
      plemoljp
      plemoljp-hs
      plemoljp-nf
      noto-fonts-cjk-sans
      noto-fonts-cjk-serif
    ];
    fontDir.enable = true;
    fontconfig = {
      enable = true;
      defaultFonts = {
        serif = [ "IBM Plex Sans JP" ];
        sansSerif = [ "IBM Plex Sans JP" ];
        monospace = [ "PlemolJP Console NF" ];
      };
    };
  };

  services.xserver.xkb = {
    layout = "us";
    variant = "";
  };

  services.displayManager = {
    autoLogin.user = "totto2727";
    cosmic-greeter.enable = true;
  };
  services.desktopManager.cosmic.enable = true;
  services.logind.settings.Login = {
    IdleAction = "ignore";
    HandleLidSwitch = "suspend";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
  };
  services.system76-scheduler.enable = true;
  environment.sessionVariables.COSMIC_DATE_CONTROL_ENABLED = "1";

  services.flatpak.enable = true;

  environment.systemPackages = with pkgs; [
    neovim
    git
    mangohud
    cosmic-store
  ];

  users.users.totto2727 = {
    isNormalUser = true;
    description = "totto2727";
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOdmfQ2dZm0ry5ieimF79EcGNErSGX4XSApdOrXQe8iR openpgp:0x41B5D669"
    ];
  };

  programs.zsh.enable = true;
}
