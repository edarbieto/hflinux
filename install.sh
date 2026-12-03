#!/usr/bin/env bash
# =============================================================================
#  hflinux / install.sh - Arch Linux base install (no archinstall)
#
#  From the live ISO (UEFI, with internet):
#    curl -fsSL https://raw.githubusercontent.com/edarbieto/hflinux/master/install.sh -o install.sh && bash install.sh
#
#  Asks:  disk, hostname, user, password, LUKS (y/n) + passphrase, timezone.
#  Fixed: en_US.UTF-8, us keymap, GPT (ESP 2G + ext4 root), systemd-boot + UKI,
#         zram (zstd), NetworkManager (iwd backend), pipewire, bluetooth, cups,
#         ufw enabled, user in wheel + sudo, root locked. UEFI only.
#  Secure Boot: if the firmware is in Setup Mode, enrolls own + Microsoft keys
#         with sbctl and signs the bootloader and UKIs.
#  Firmware check first: shows whether Secure Boot is in Setup Mode and a TPM 2.0
#         is present; if not, offers to reboot into the firmware setup.
#
#  Every question can be answered via environment variable (unattended runs):
#    HF_DISK HF_HOSTNAME HF_USER HF_PASSWORD HF_LUKS(y/n) HF_LUKS_PASSWORD
#    HF_TIMEZONE HF_YES=1 (skip confirmation) HF_REBOOT(y/n/poweroff)
#    HF_FIRMWARE(c/f/q, only asked if Setup Mode or TPM 2.0 is missing)
# =============================================================================
set -Eeuo pipefail

# --- Fixed configuration ------------------------------------------------------
LOCALE="en_US.UTF-8"
KEYMAP="us"
ESP_SIZE="2G"
LOADER_TIMEOUT=3
PACKAGES=(
  base linux linux-firmware sudo curl
  networkmanager iwd
  zram-generator
  pipewire pipewire-alsa pipewire-jack pipewire-pulse gst-plugin-pipewire libpulse wireplumber sof-firmware
  bluez bluez-utils
  cups cups-pk-helper ghostscript
  ufw
  noto-fonts noto-fonts-emoji noto-fonts-cjk ttf-liberation ttf-dejavu
)
SERVICES=(NetworkManager bluetooth cups ufw systemd-timesyncd systemd-boot-update fstrim.timer)

# --- Helpers ------------------------------------------------------------------
msg()  { printf '\n\e[1;34m==>\e[0m \e[1m%s\e[0m\n' "$*"; }
warn() { printf '\e[1;33m  ! %s\e[0m\n' "$*" >&2; }
die()  { printf '\n\e[1;31m!! %s\e[0m\n' "$*" >&2; exit 1; }
trap 'die "Failed (line $LINENO): $BASH_COMMAND"' ERR

# ask VAR "question" [default] [validator]  - uses $VAR if already set in the environment
ask() {
  local var=$1 prompt=$2 def=${3-} check=${4-true} val=${!1-}
  while :; do
    if [[ -z $val ]]; then
      read -r -p "$prompt${def:+ [$def]}: " val </dev/tty
      val=${val:-$def}
    fi
    if [[ -n $val ]] && "$check" "$val"; then printf -v "$var" '%s' "$val"; return; fi
    warn "Invalid value: '$val'"; val=
  done
}
ask_pass() {
  local var=$1 prompt=$2 a b
  [[ -n ${!1-} ]] && return
  while :; do
    read -r -s -p "$prompt: " a </dev/tty; echo >&2
    read -r -s -p "Repeat: " b </dev/tty; echo >&2
    if [[ -n $a && $a == "$b" ]]; then printf -v "$var" '%s' "$a"; return; fi
    warn "Empty or doesn't match."
  done
}
# Timezone with Tab completion: readline completes filenames relative to zoneinfo/
ask_timezone() {
  local val=${HF_TIMEZONE-}
  while ! valid_tz "$val"; do
    [[ -z $val ]] || warn "Unknown timezone: '$val'"
    pushd /usr/share/zoneinfo >/dev/null
    read -r -e -p "Timezone (Region/City or UTC, Tab to complete): " val </dev/tty || true
    popd >/dev/null
  done
  HF_TIMEZONE=$val
}
valid_host()   { [[ $1 =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; }
valid_user()   { [[ $1 =~ ^[a-z_][a-z0-9_-]{0,31}$ && $1 != root ]]; }
valid_tz()     { [[ $1 =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ &&
                    $(head -c4 "/usr/share/zoneinfo/$1" 2>/dev/null || true) == TZif ]]; }
valid_yn()     { [[ $1 =~ ^[yYnN]$ ]]; }
valid_reboot() { [[ $1 =~ ^([yYnN]|poweroff)$ ]]; }
valid_disk()   { [[ -b $1 && $(lsblk -dno TYPE "$1") == disk ]]; }
yes() { [[ $1 =~ ^[yY] ]]; }
valid_fw()     { [[ $1 =~ ^[cfq]$ ]]; }
# Global EFI variable as a number: 4-byte attributes + 1-byte value. Empty if missing.
# (Always returns 0: it runs inside $(), where a failure would fire the ERR trap.)
efivar_u8() {
  local f=/sys/firmware/efi/efivars/$1-8be4df61-93ca-11d2-aa0d-00e098032b8c
  if [[ -r $f ]]; then od -An -t u1 -j4 -N1 "$f" | tr -d ' '; fi
}
# Firmware in Secure Boot Setup Mode (no PK enrolled)?
setup_mode() { [[ $(efivar_u8 SetupMode) == 1 ]]; }
has_tpm2() {
  local f=/sys/class/tpm/tpm0/tpm_version_major
  [[ -r $f ]] && [[ $(<"$f") == 2 ]]
}
ok()  { printf '  \e[1;32m[ok]\e[0m %s\n' "$*"; }
bad() { printf '  \e[1;33m[!!]\e[0m %s\n' "$*"; }
part() { if [[ $DISK =~ [0-9]$ ]]; then echo "${DISK}p$1"; else echo "$DISK$1"; fi; }

# A stalled mirror ("Operation too slow") aborts the whole pacstrap. Retry, and
# first comment out the mirror that failed (taken from the log), as long as
# another one is left. Packages already downloaded stay in /mnt's cache, and
# the edited mirrorlist is copied into the new system too.
pacstrap_retry() {
  local i bad list=/etc/pacman.d/mirrorlist
  for i in 1 2 3; do
    pacstrap -K /mnt "$@" && return 0
    (( i < 3 )) || break
    bad=$(sed -n "s/.*failed retrieving file '[^']*' from \([^ ]*\) .*/\1/p" "$LOG" | tail -n1)
    if [[ -n $bad ]] && (( $(grep -c '^Server' "$list") > 1 )); then
      awk -v h="//$bad/" '/^Server/ && index($0, h) { $0 = "#" $0 } 1' "$list" >"$list.new"
      mv "$list.new" "$list"
      warn "Dropped mirror $bad"
    fi
    warn "pacstrap failed (attempt $i/3), retrying in 15 s..."
    sleep 15
  done
  die "pacstrap failed 3 times (mirror or network trouble?). Re-run install.sh: it starts over safely."
}

# --- Checks -------------------------------------------------------------------
[[ $EUID -eq 0 ]]          || die "Run as root (you already are on the live ISO)."
[[ -d /run/archiso ]]      || die "This must run from the Arch live ISO."
[[ -d /sys/firmware/efi ]] || die "UEFI boot required (systemd-boot + UKI)."
curl -fsS --max-time 10 -o /dev/null https://archlinux.org \
  || die "No internet. Wifi: iwctl station wlan0 connect <SSID>"

# --- Firmware readiness -------------------------------------------------------
# Secure Boot keys can only be enrolled in Setup Mode, and setup.sh needs the TPM
# for LUKS auto-unlock. Fixing either means a BIOS visit, so check before asking
# anything, and offer to reboot straight into the firmware setup.
if setup_mode; then SECURE_BOOT=1; PACKAGES+=(sbctl); else SECURE_BOOT=0; fi
if has_tpm2; then TPM2=1; else TPM2=0; fi
msg "Firmware"
if ((SECURE_BOOT)); then
  ok "Secure Boot: Setup Mode, own + Microsoft keys will be enrolled"
else
  bad "Secure Boot: not in Setup Mode (SecureBoot=$(efivar_u8 SecureBoot), keys already enrolled), it will be skipped"
  echo "       BIOS: enable Secure Boot and clear the keys (\"Reset to Setup Mode\" / \"Delete all keys\")"
fi
if ((TPM2)); then
  ok "TPM 2.0: found, setup.sh can enroll LUKS auto-unlock"
else
  bad "TPM 2.0: not found, LUKS will always ask for the passphrase"
  echo "       BIOS: enable the TPM (Intel PTT / AMD fTPM / Security Chip)"
fi
if ! ((SECURE_BOOT && TPM2)); then
  ask HF_FIRMWARE "Continue anyway (c), reboot into firmware setup (f) or quit (q)?" "" valid_fw
  case $HF_FIRMWARE in
    f) systemctl reboot --firmware-setup \
         || die "This firmware can't be rebooted into setup. Reboot and enter it manually."
       exit 0 ;;
    q) die "Aborted." ;;
  esac
fi

# --- Questions ----------------------------------------------------------------
msg "Configuration"

if [[ -z ${HF_DISK-} ]]; then
  # Exclude the USB the ISO booted from
  boot_disk="$(lsblk -no PKNAME "$(findmnt -no SOURCE /run/archiso/bootmnt 2>/dev/null)" 2>/dev/null || true)"
  mapfile -t disks < <(lsblk -dnpo NAME,TYPE,RO -e 7,11 | awk -v b="/dev/$boot_disk" '$2=="disk" && $3==0 && $1!=b {print $1}')
  (( ${#disks[@]} )) || die "No disks found."
  echo "Available disks (the chosen one is wiped ENTIRELY):"
  for i in "${!disks[@]}"; do
    printf '  %d) %s\n' $((i + 1)) "$(lsblk -dno NAME,SIZE,MODEL,TRAN "${disks[i]}" | xargs)"
  done
  valid_idx() { [[ $1 =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= ${#disks[@]} )); }
  ask n "Disk" "$( (( ${#disks[@]} == 1 )) && echo 1)" valid_idx
  HF_DISK=${disks[n - 1]}
fi
valid_disk "$HF_DISK" || die "$HF_DISK is not a disk."
DISK=$HF_DISK

ask HF_HOSTNAME "Hostname" "" valid_host
ask HF_USER "Username" "" valid_user
ask_pass HF_PASSWORD "Password for $HF_USER"
ask HF_LUKS "Encrypt disk with LUKS? (y/n)" "y" valid_yn
if yes "$HF_LUKS"; then ask_pass HF_LUKS_PASSWORD "LUKS passphrase"; fi
ask_timezone

cat <<EOF

  Disk      $DISK  ($(lsblk -dno SIZE,MODEL "$DISK" | xargs))  -> ESP $ESP_SIZE + ext4 root
  LUKS      $(yes "$HF_LUKS" && echo yes || echo no)
  SecBoot   $( ((SECURE_BOOT)) && echo "enroll own + Microsoft keys (firmware in Setup Mode)" \
                               || echo "skipped (firmware not in Setup Mode)")
  TPM2      $( ((TPM2)) && echo "found (setup.sh enrolls auto-unlock)" || echo "not found")
  Hostname  $HF_HOSTNAME
  User      $HF_USER (wheel, sudo)
  Timezone  $HF_TIMEZONE
  Locale    $LOCALE / keymap $KEYMAP

EOF
if [[ ${HF_YES-} != 1 ]]; then
  read -r -p "EVERYTHING on $DISK will be ERASED. Type 'yes' to continue: " ok </dev/tty
  [[ $ok == yes ]] || die "Aborted."
fi

LOG=/tmp/hflinux-install.log
exec > >(tee -a "$LOG") 2>&1

# --- Prepare live ISO ---------------------------------------------------------
msg "Preparing live ISO"
timedatectl set-ntp true
while [[ $(systemctl show -p ActiveState --value pacman-init.service) == activating ]]; do sleep 1; done
sed -i -e 's/^#Color/Color/' -e 's/^#\?ParallelDownloads.*/ParallelDownloads = 5/' /etc/pacman.conf
case "$(grep -m1 vendor_id /proc/cpuinfo)" in
  *GenuineIntel*) PACKAGES+=(intel-ucode) ;;
  *AuthenticAMD*) PACKAGES+=(amd-ucode) ;;
esac

# --- Disk ---------------------------------------------------------------------
msg "Partitioning $DISK"
umount -R /mnt 2>/dev/null || true
cryptsetup close root 2>/dev/null || true
swapoff -a
wipefs -af "$DISK"
sgdisk --zap-all "$DISK"
sgdisk -n1:0:+"$ESP_SIZE" -t1:ef00 -c1:EFI -n2:0:0 -t2:8304 -c2:root "$DISK"
partprobe "$DISK"; udevadm settle
ESP=$(part 1); ROOTP=$(part 2)

if yes "$HF_LUKS"; then
  msg "LUKS2 on $ROOTP"
  printf '%s' "$HF_LUKS_PASSWORD" | cryptsetup luksFormat --type luks2 --batch-mode --key-file=- "$ROOTP"
  printf '%s' "$HF_LUKS_PASSWORD" | cryptsetup open --key-file=- "$ROOTP" root
  ROOT_DEV=/dev/mapper/root
  CMDLINE="rd.luks.name=$(blkid -s UUID -o value "$ROOTP")=root root=/dev/mapper/root"
  # sd-encrypt (not encrypt): allows TPM2/FIDO2 unlock via systemd-cryptenroll later.
  # keyboard before autodetect: every keyboard driver in the image, so a USB
  # keyboard can type the passphrase even if it wasn't plugged in at build time
  HOOKS="base systemd keyboard autodetect microcode modconf kms sd-vconsole block sd-encrypt filesystems fsck"
else
  ROOT_DEV=$ROOTP
  HOOKS="base systemd keyboard autodetect microcode modconf kms sd-vconsole block filesystems fsck"
fi

mkfs.fat -F 32 -n EFI "$ESP"
mkfs.ext4 -F -L root "$ROOT_DEV"
[[ -n ${CMDLINE-} ]] || CMDLINE="root=UUID=$(blkid -s UUID -o value "$ROOT_DEV")"
CMDLINE+=" rw zswap.enabled=0"

mount "$ROOT_DEV" /mnt
# ESP not world-readable (bootctl refuses a world-readable random seed). pacman
# then notes "directory permissions differ on /boot" when it installs the
# filesystem package: expected, the mount options win.
mount --mkdir -o fmask=0077,dmask=0077 "$ESP" /mnt/boot

# --- Packages -----------------------------------------------------------------
msg "pacstrap"
install -Dm644 /dev/stdin /mnt/etc/vconsole.conf <<<"KEYMAP=$KEYMAP"   # before mkinitcpio runs
pacstrap_retry "${PACKAGES[@]}"
genfstab -U /mnt >>/mnt/etc/fstab

# --- System -------------------------------------------------------------------
msg "Configuring system"
ln -sf "/usr/share/zoneinfo/$HF_TIMEZONE" /mnt/etc/localtime
arch-chroot /mnt hwclock --systohc
sed -i "s/^#\($LOCALE \)/\1/" /mnt/etc/locale.gen
arch-chroot /mnt locale-gen
echo "LANG=$LOCALE" >/mnt/etc/locale.conf
echo "$HF_HOSTNAME" >/mnt/etc/hostname
sed -i -e 's/^#Color/Color/' -e 's/^#\?ParallelDownloads.*/ParallelDownloads = 5/' /mnt/etc/pacman.conf

# Network: NetworkManager handles wired; iwd only does wifi (NM starts it, not enabled)
install -Dm644 /dev/stdin /mnt/etc/NetworkManager/conf.d/wifi_backend.conf <<'EOF'
[device]
wifi.backend=iwd
EOF

# Swap on zram (zswap disabled in cmdline)
install -Dm644 /dev/stdin /mnt/etc/systemd/zram-generator.conf <<'EOF'
[zram0]
compression-algorithm = zstd
EOF

# Firewall: ufw enabled (default policy: deny incoming, allow outgoing)
sed -i 's/^ENABLED=no/ENABLED=yes/' /mnt/etc/ufw/ufw.conf

# --- Boot: UKI + systemd-boot -------------------------------------------------
msg "UKI + systemd-boot"
echo "$CMDLINE" >/mnt/etc/kernel/cmdline
sed -i "s/^HOOKS=.*/HOOKS=($HOOKS)/" /mnt/etc/mkinitcpio.conf
cat >/mnt/etc/mkinitcpio.d/linux.preset <<'EOF'
# hflinux: UKIs only, on the ESP
ALL_kver="/boot/vmlinuz-linux"
PRESETS=('default' 'fallback')
default_uki="/boot/EFI/Linux/arch-linux.efi"
fallback_uki="/boot/EFI/Linux/arch-linux-fallback.efi"
fallback_options="-S autodetect"
EOF
mkdir -p /mnt/boot/EFI/Linux
arch-chroot /mnt mkinitcpio -P
rm -f /mnt/boot/initramfs-*.img

# Secure Boot: own keys + Microsoft's (needed by GPU/NIC option ROMs on real hardware).
# The .efi.signed copy makes bootctl and systemd-boot-update install a signed loader;
# sbctl's pacman/mkinitcpio hooks re-sign everything on future updates.
if ((SECURE_BOOT)); then
  msg "Secure Boot (sbctl)"
  arch-chroot /mnt sbctl create-keys
  arch-chroot /mnt sbctl enroll-keys --microsoft
  arch-chroot /mnt sbctl sign -s -o /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed \
                                    /usr/lib/systemd/boot/efi/systemd-bootx64.efi
  arch-chroot /mnt sbctl sign -s /boot/EFI/Linux/arch-linux.efi
  arch-chroot /mnt sbctl sign -s /boot/EFI/Linux/arch-linux-fallback.efi
fi

arch-chroot /mnt bootctl --variables=yes install   # in a chroot bootctl skips NVRAM unless forced
if ((SECURE_BOOT)); then
  arch-chroot /mnt sbctl sign -s /boot/EFI/BOOT/BOOTX64.EFI
  arch-chroot /mnt sbctl sign -s /boot/EFI/systemd/systemd-bootx64.efi
  # The linux package copies the plain kernel to the ESP too. The UKIs boot,
  # not this file, but sbctl verify flags any unsigned PE there; signed, it
  # stays signed on kernel updates (sbctl's pacman hook)
  arch-chroot /mnt sbctl sign -s /boot/vmlinuz-linux
  arch-chroot /mnt sbctl verify
fi
cat >/mnt/boot/loader/loader.conf <<EOF
default arch-linux.efi
timeout $LOADER_TIMEOUT
editor no
EOF

# --- Services -----------------------------------------------------------------
msg "Services"
systemctl --root=/mnt enable "${SERVICES[@]}"   # pipewire user units are enabled by their packages

# --- User ---------------------------------------------------------------------
msg "User $HF_USER"
arch-chroot /mnt useradd -m -G wheel -s /bin/bash "$HF_USER"
printf '%s:%s\n' "$HF_USER" "$HF_PASSWORD" | arch-chroot /mnt chpasswd
install -m 0440 /dev/stdin "/mnt/etc/sudoers.d/00_$HF_USER" <<<"$HF_USER ALL=(ALL) ALL"
arch-chroot /mnt visudo -c >/dev/null
arch-chroot /mnt passwd -l root

# --- Done ---------------------------------------------------------------------
msg "Installation finished"
cp "$LOG" /mnt/var/log/hflinux-install.log
sync
umount -R /mnt
yes "$HF_LUKS" && cryptsetup close root

cat <<EOF

  Done. Remove the USB/ISO and boot the new system.
  Login: $HF_USER  -> then run setup.sh
$( ((SECURE_BOOT)) && echo "  Secure Boot: keys enrolled. If firmware doesn't enforce it yet, enable it in the BIOS.")
  Wifi:  nmcli device wifi connect <SSID> --ask   (or nmtui)

EOF
ask HF_REBOOT "Reboot now? (y/n)" "y" valid_reboot
case "$HF_REBOOT" in
  poweroff) poweroff ;;
  [yY]*)    reboot ;;
esac
