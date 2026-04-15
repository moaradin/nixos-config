# configuration.nix
#
# Main NixOS system configuration.
# Assumes nixos-unstable for bleeding-edge packages.
#
# Highlights:
#   • KDE Plasma 6 + Wayland + SDDM
#   • systemd-initrd BTRFS rollback (impermanence)
#   • environment.persistence."/persist" for important state
#   • Pipewire audio, NetworkManager, QEMU guest tools
#   • mutableUsers = false  (all users defined in config)
#
# ── Before you install ────────────────────────────────────────────────────────
#   • Change `networking.hostName` to whatever you like.
#   • Change `time.timeZone` to your local zone (e.g. "America/New_York").
#   • Change the username from "nixos" to your preferred name everywhere.
#   • Replace `initialPassword` with a proper hashed password:
#       Run: mkpasswd -m sha-512
#       Then set: hashedPassword = "...the output...";
# ─────────────────────────────────────────────────────────────────────────────

{ config, pkgs, inputs, lib, ... }:

{
  # ── Bootloader ───────────────────────────────────────────────────────────────
  boot.loader = {
    systemd-boot.enable      = true;
    efi.canTouchEfiVariables = true;
    # Keep the last 5 generations in the boot menu to avoid filling /boot
    systemd-boot.configurationLimit = 5;
  };

  # ── Kernel ───────────────────────────────────────────────────────────────────
  # Latest stable kernel from nixos-unstable; swap for pkgs.linuxPackages if
  # you prefer a pinned LTS kernel.
  boot.kernelPackages = pkgs.linuxPackages_latest;

  # ── systemd in stage-1 (required for the rollback service) ───────────────────
  boot.initrd.systemd.enable = true;

  # ── BTRFS rollback service ────────────────────────────────────────────────────
  #
  # Fires in the initrd before / is mounted.
  # 1. Mounts the raw BTRFS volume (subvol=/).
  # 2. Deletes all child subvolumes inside /root, then /root itself.
  # 3. Re-creates /root from the /root-blank read-only snapshot.
  # 4. Unmounts and lets the normal boot continue.
  #
  # The result: every boot starts with a pristine root, while /nix, /home,
  # /persist, and /var/log survive untouched.
  boot.initrd.systemd.services.rollback = {
    description = "Rollback BTRFS root subvolume to a pristine state";
    wantedBy    = [ "initrd.target" ];
    after       = [ "initrd-root-device.target"];
    before      = [ "sysroot.mount" ];
    unitConfig.DefaultDependencies = "no";
    serviceConfig.Type = "oneshot";
    script = ''
      mkdir -p /mnt

      # Mount the top-level BTRFS volume (not a subvolume)
      mount -t btrfs -o subvol=/ /dev/disk/by-label/NIXOS /mnt

      # Delete any child subvolumes that have been created inside /root
      # (systemd / portables creates these; without this step the snapshot
      #  deletion below will fail)
      btrfs subvolume list -o /mnt/root |
        cut -f9 -d' '                   |
        while read subvolume; do
          echo "deleting /$subvolume subvolume..."
          btrfs subvolume delete "/mnt/$subvolume"
        done &&
        echo "deleting /root subvolume..." &&
        btrfs subvolume delete /mnt/root

      echo "restoring blank /root subvolume..."
      btrfs subvolume snapshot /mnt/root-blank /mnt/root

      umount /mnt
    '';
  };

  # ── Filesystems: mark persistent subvolumes as needed for boot ───────────────
  # disko sets up the mount points; we only need to add neededForBoot here so
  # the impermanence bind-mounts work correctly in early boot.
  fileSystems."/persist".neededForBoot  = true;
  fileSystems."/var/log".neededForBoot  = true;

  # ── Impermanence ─────────────────────────────────────────────────────────────
  # Anything listed here is bind-mounted from /persist into the ephemeral root
  # so it survives the rollback. Add directories/files as you discover you need
  # them (e.g. /var/lib/docker, /var/lib/cups …).
  environment.persistence."/persist" = {
    hideMounts = true;    # keeps `mount` output clean

    directories = [
      "/etc/nixos"                               # your config lives here
      "/etc/NetworkManager/system-connections"   # saved Wi-Fi / VPN profiles
      "/var/db/sudo"                             # sudo lecture timestamps
      "/var/lib/bluetooth"                       # paired BT devices
      "/var/lib/systemd/coredump"                # optional: core dumps
    ];

    files = [
      "/etc/machine-id"                          # stable machine identity
      "/etc/ssh/ssh_host_ed25519_key"
      "/etc/ssh/ssh_host_ed25519_key.pub"
      "/etc/ssh/ssh_host_rsa_key"
      "/etc/ssh/ssh_host_rsa_key.pub"
    ];
  };

  # ── Networking ───────────────────────────────────────────────────────────────
  networking.hostName         = "nixos-vm";    # ← change this
  networking.networkmanager.enable = true;

  # ── Locale & time ────────────────────────────────────────────────────────────
  time.timeZone      = "America/New_York";                  # ← change this
  i18n.defaultLocale = "en_US.UTF-8";
  console.keyMap     = "us";

  # ── KDE Plasma 6 + Wayland + SDDM ────────────────────────────────────────────
  services.displayManager.sddm = {
    enable          = true;
    wayland.enable  = true;    # forces SDDM itself to run on Wayland
  };

  services.desktopManager.plasma6.enable = true;

  # Tell Electron / Chromium apps to prefer Wayland over XWayland
  environment.sessionVariables = {
    NIXOS_OZONE_WL = "1";
  };


  # ── Audio (Pipewire) ─────────────────────────────────────────────────────────
  services.pulseaudio.enable = false;
  security.rtkit.enable      = true;
  services.pipewire = {
    enable            = true;
    alsa.enable       = true;
    alsa.support32Bit = true;
    pulse.enable      = true;   # PulseAudio-compatible server
    # jack.enable = true;       # uncomment if you need JACK
  };

  # ── Fonts ────────────────────────────────────────────────────────────────────
  fonts.packages = with pkgs; [
    noto-fonts
    noto-fonts-cjk-sans
    noto-fonts-color-emoji
    nerd-fonts.jetbrains-mono
    nerd-fonts.fira-code
  ];

  # ── Users ────────────────────────────────────────────────────────────────────
  # mutableUsers = false means ALL passwords must be declared here.
  # Passwords are baked into the Nix store (on the persistent /nix subvolume)
  # and /etc/shadow is regenerated from this config on every nixos-rebuild.
  # This means passwords survive the root wipe on reboot automatically —
  # you do NOT need to persist /etc/shadow manually.
  #
  # IMPORTANT: with mutableUsers = false, `passwd` changes are lost on reboot.
  # Always set passwords here and rebuild.
  #
  # Generate a hash with:  mkpasswd -m sha-512
  # Then replace initialPassword with:  hashedPassword = "the-output";
  users.mutableUsers = false;

  # Root account — must be declared explicitly or the root password set
  # during nixos-install will be wiped on first reboot (it lives in the
  # ephemeral /etc/shadow, not in the Nix store).
  users.users.root = {
    # Replace with hashedPassword after running: mkpasswd -m sha-512
    #hashedPasswordFile = "/persist/secrets/root.hash";
    initialPassword = "changeme";
  };

  users.users.moara = {          # ← change "nixos" to your preferred username
    isNormalUser  = true;
    description   = "Moara";
    extraGroups   = [ "wheel" "networkmanager" "audio" "video" ];
    # Replace with hashedPassword after running: mkpasswd -m sha-512
    #hashedPasswordFile = "/persist/secrets/moara.hash";
    initialPassword = "changeme";
  };

  # ── Essential system packages ─────────────────────────────────────────────────
  environment.systemPackages = with pkgs; [
    # ── Shell / CLI utilities ─────────────────────────────────────────
    git
    neovim
    vim
    wget
    curl
    htop
    btop
    tree
    ripgrep
    fd
    fzf
    unzip
    zip
    file
    which
    fastfetch
    pciutils       # lspci
    usbutils       # lsusb

    # ── Wayland tooling ───────────────────────────────────────────────
    wl-clipboard
    #wlr-randr      # display management on wlroots compositors
    xdg-utils
    xdg-user-dirs

    # ── Networking ────────────────────────────────────────────────────
    networkmanagerapplet

    # ── KDE/Plasma extras ─────────────────────────────────────────────
    kdePackages.kate             # KDE text editor
    kdePackages.ark              # archive manager
    kdePackages.dolphin          # file manager (usually pulled in by plasma6 but explicit here)
    kdePackages.konsole          # KDE terminal emulator
    kdePackages.spectacle        # screenshot tool
    kdePackages.gwenview         # image viewer

    # ── Browser ───────────────────────────────────────────────────────
    #firefox
    inputs.zen-browser.packages.${pkgs.stdenv.hostPlatform.system}.default


    # ── Miscellaneous ─────────────────────────────────────────────────
    libnotify        # notify-send
  ];

  # ── Programs with extra NixOS integration ────────────────────────────────────
  programs.git.enable   = true;
  programs.bash.enable  = true;

  # ── QEMU / SPICE guest tools (VM quality-of-life) ────────────────────────────
  services.qemuGuest.enable      = true;
  services.spice-vdagentd.enable = true;   # clipboard & resolution sync in SPICE

  # ── Nix daemon settings ───────────────────────────────────────────────────────
  nix = {
    settings = {
      experimental-features  = [ "nix-command" "flakes" ];
      auto-optimise-store    = true;
      # Speed up builds with the Nix community cache
      substituters          = [ "https://cache.nixos.org" ];
      trusted-public-keys   = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      ];
    };

    # Weekly garbage collection — keeps the last 7 days of generations
    gc = {
      automatic = true;
      dates     = "weekly";
      options   = "--delete-older-than 7d";
    };
  };

  # ── Allow non-free packages ───────────────────────────────────────────────────
  nixpkgs.config.allowUnfree = true;

  # ── State version ─────────────────────────────────────────────────────────────
  # This should match the NixOS release you are installing from.
  # nixos-unstable tracks the next release; "25.05" is a safe value.
  # Do NOT change this after initial install — it controls stateful defaults.
  system.stateVersion = "25.05";
}
