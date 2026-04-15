# disk-config.nix
#
# Declarative disk layout via disko (github:nix-community/disko).
#
# Layout on /dev/vda (no encryption):
#   vda1  1 GiB    FAT32   /boot  (EFI System Partition)
#   vda2  4 GiB    swap
#   vda3  rest     BTRFS   NIXOS  (labelled "NIXOS" for the rollback service)
#
# BTRFS subvolumes:
#   /root    →  /           (wiped on every boot by the rollback service)
#   /home    →  /home
#   /nix     →  /nix
#   /persist →  /persist    (your permanent state lives here)
#   /log     →  /var/log
#
# The postCreateHook below takes a read-only snapshot of /root called
# /root-blank immediately after disko formats the disk. The initrd rollback
# service restores /root from this snapshot on every boot.
#
# ── Installation quick-start ───────────────────────────────────────────────────
#
#   1. Boot the NixOS installer ISO.
#   2. Clone / copy your flake onto the ISO environment.
#   3. Run disko to partition, format, and create the blank snapshot:
#
#        sudo nix --extra-experimental-features "nix-command flakes" \
#          run github:nix-community/disko -- \
#          --mode disko /path/to/disk-config.nix
#
#   4. Generate hardware config (for kernel modules etc.):
#
#        sudo nixos-generate-config --root /mnt --no-filesystems
#        # Copy the generated hardware-configuration.nix into your flake dir.
#        # In that file, add  neededForBoot = true  to /persist and /var/log.
#
#   5. Install:
#
#        sudo nixos-install --flake /path/to/flake#nixos
#
# ──────────────────────────────────────────────────────────────────────────────

{ ... }: {

  disko.devices = {
    disk = {
      main = {
        type   = "disk";
        device = "/dev/vda";        # ← adjust if your VM disk differs

        content = {
          type = "gpt";

          partitions = {

            # ── EFI / Boot ───────────────────────────────────────────────────
            ESP = {
              priority = 1;
              name     = "ESP";
              size     = "1G";
              type     = "EF00";   # EFI System Partition
              content = {
                type       = "filesystem";
                format     = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };

            # ── Swap ─────────────────────────────────────────────────────────
            # 4 GiB is comfortable for a typical VM.
            # Increase if you plan to hibernate, or remove if RAM is plentiful.
            swap = {
              priority = 2;
              size = "4G";
              content = {
                type = "swap";
              };
            };

            # ── BTRFS root ───────────────────────────────────────────────────
            root = {
              priority = 3;
              size = "100%";

              content = {
                type      = "btrfs";
                extraArgs = [ "-L" "NIXOS" "-f" ];

                # ── Blank snapshot for impermanence rollback ─────────────────
                # Runs once, right after disko formats the partition.
                # Creates a read-only /root-blank that the initrd service uses
                # to restore / on every boot.
                postCreateHook = ''
                  MNTPOINT=$(mktemp -d)
                  mount -t btrfs -o subvol=/ /dev/disk/by-label/NIXOS "$MNTPOINT"
                  btrfs subvolume snapshot -r "$MNTPOINT/root" "$MNTPOINT/root-blank"
                  umount "$MNTPOINT"
                  rmdir  "$MNTPOINT"
                '';

                subvolumes = {

                  # Wiped on boot → ephemeral root
                  "/root" = {
                    mountpoint   = "/";
                    mountOptions = [ "subvol=root" "compress=zstd" "noatime" ];
                  };

                  # Persistent home (survives reboots)
                  "/home" = {
                    mountpoint   = "/home";
                    mountOptions = [ "subvol=home" "compress=zstd" "noatime" ];
                  };

                  # Nix store — never wiped, no need to persist via impermanence
                  "/nix" = {
                    mountpoint   = "/nix";
                    mountOptions = [ "subvol=nix" "compress=zstd" "noatime" ];
                  };

                  # Your persistent state (machine-id, network configs, sudo db …)
                  "/persist" = {
                    mountpoint   = "/persist";
                    mountOptions = [ "subvol=persist" "compress=zstd" "noatime" ];
                  };

                  # Persistent logs
                  "/log" = {
                    mountpoint   = "/var/log";
                    mountOptions = [ "subvol=log" "compress=zstd" "noatime" ];
                  };

                };
              };
            };

          }; # partitions
        };
      };
    };
  };
}
