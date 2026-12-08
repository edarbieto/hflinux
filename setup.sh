#!/usr/bin/env bash
# =============================================================================
#  hflinux / setup.sh - everything after the base install
#
#  On the freshly installed system, logged in as your user:
#    curl -fsSL https://raw.githubusercontent.com/edarbieto/hflinux/master/setup.sh -o setup.sh && bash setup.sh
#
#  Asks:  git user.name and user.email, a wallpaper theme (only at the start;
#         then runs unattended).
#  Does:  TPM2 auto-unlock, mirrors (reflector), packages (pacman + AUR via
#         yay), i3 with startx on tty1 (no display manager, Super as mod, rofi,
#         screenshots, volume/brightness OSD + bar), a wallpaper on the theme
#         (wallhaven.cc, next/previous keys), default apps, keyring +
#         SSH agent, fwupd under Secure Boot, zsh + oh-my-zsh, git, rust, go,
#         python (uv), node (nvm), battery charge thresholds, services (incl.
#         docker).
#
#  Safe to re-run: every step checks what is already done, and existing config
#  files are never overwritten.
#  Starts with a status check (LUKS, Secure Boot, TPM). If Secure Boot is off
#  while LUKS + TPM are there, offers to reboot into the firmware setup first.
#  Ends saying whether a reboot is needed (kernel updated, TPM just enrolled).
#  Answers via environment: HF_GIT_NAME HF_GIT_EMAIL HF_WALLPAPER (theme or none)
#    HF_SSH_KEY (optional, not asked: a public key line for ~/.ssh/authorized_keys)
#    HF_FIRMWARE(c/f/q, only asked in the Secure Boot case above)
#    HF_OVERWRITE=1 (optional, for testing: rewrite the config files a previous
#      run created instead of leaving them alone; old copies kept as *.hflinux-bak)
# =============================================================================
set -Eeuo pipefail

# --- Configuration ------------------------------------------------------------
PACMAN_PACKAGES=(
  # CLI
  base-devel git github-cli openssh tmux htop fastfetch ripgrep jq zsh vi vim neovim
  # pacman upkeep: paccache (cache cleanup timer), reflector (mirror ranking timer)
  pacman-contrib reflector
  # Archives
  7zip unrar unzip zip
  # Desktop: Xorg + i3 and what its default config uses
  xorg-server xorg-xinit xf86-input-libinput
  i3-wm i3status xsecurelock xss-lock dmenu dex network-manager-applet alacritty
  rofi libnotify   # launcher on $mod+space; notify-send for OSD/screenshot messages
  # Desktop GUI settings: displays, bluetooth, sound (+ tray icon), wallpaper (wifi: nm-applet above)
  # azote draws the wallpaper with feh on X11 and finds monitors via python-xlib
  # (also used by the Mod+Tab window switcher)
  # autorandr re-applies saved monitor layouts at login and on (un)plug
  arandr autorandr blueman pavucontrol pasystray azote feh python-xlib
  # Desktop essentials: polkit agent (GUI password prompts), notifications,
  # keyring (secrets + SSH key passphrases) and its GUI, screenshots, ~/Documents etc.
  polkit-gnome dunst gnome-keyring seahorse maim xclip xdg-user-dirs
  # compositor (no tearing), media keys, USB automount (tray), GTK theme + dark mode
  # (nwg-look writes gsettings to dconf; the gtk portal hands color-scheme to
  # Chrome/Firefox, so websites follow it via prefers-color-scheme)
  picom playerctl udiskie nwg-look dconf xdg-desktop-portal-gtk
  gnome-themes-extra   # provides the Adwaita-dark theme name for GTK3
  papirus-icon-theme   # ICON_THEME below
  # Fonts: Latin, Cyrillic, Greek, Arabic, Hebrew, Indic... + CJK + emoji,
  # and metric-compatible Arial/Times/Courier for documents
  noto-fonts noto-fonts-cjk noto-fonts-emoji ttf-dejavu ttf-liberation
  adobe-source-sans-fonts ttf-iosevka-nerd   # UI_FONT and MONO_FONT below
  # Files: manager (gvfs = trash + USB/remote mounts, tumbler = thumbnails),
  # archives from its right-click menu, PDF viewer
  thunar gvfs tumbler xarchiver thunar-archive-plugin evince
  # Laptop: brightness keys, power profiles; firmware updates (LVFS)
  brightnessctl power-profiles-daemon fwupd
  # Containers
  docker docker-compose docker-buildx
  # Apps
  firefox zed tailscale remmina freerdp vlc vlc-plugins-all keepassxc
  discord telegram-desktop dbeaver
  sublime-text   # from Sublime HQ's own pacman repo, see step_repos
  # Languages (go is installed from go.dev, node via nvm)
  rustup uv
)
AUR_PACKAGES=(google-chrome visual-studio-code-bin anydesk-bin)
# Sublime Text's official repo (https://www.sublimetext.com/docs/linux_repositories.html)
SUBLIME_REPO=https://download.sublimetext.com/arch/stable/x86_64
SUBLIME_KEY=1EDDE2CDFC025D17F6DA9EC0ADAE6AD28A8F901A
AUR_HELPER=yay-git
# autorandr.service: re-detect monitors after resume; docker.socket: starts dockerd on first use
# paccache.timer: keep the last 3 versions of each package; reflector.timer: re-rank mirrors weekly
SERVICES=(tailscaled autorandr power-profiles-daemon docker.socket paccache.timer reflector.timer)
USER_SERVICES=(gnome-keyring-daemon.socket gcr-ssh-agent.socket)   # systemctl --user
USER_GROUPS=(docker)
FWUPD_EFI=/usr/lib/fwupd/efi/fwupdx64.efi
# i3 mod key: Super. With X11_OPTIONS below, Super is the key next to the space
# bar (where Cmd is on a Mac) and apps never see it, so no binding clashes.
I3_MOD=Mod4            # Mod4 = Super/Win, Mod1 = Alt
# Default apps (desktop file names in /usr/share/applications)
BROWSER_APP=google-chrome.desktop
EDITOR_APP=sublime_text.desktop
FILES_APP=thunar.desktop
# Battery charge thresholds (ThinkPads and others that expose them): stop
# charging at BATTERY_STOP %, start again below BATTERY_START %
BATTERY_START=75; BATTERY_STOP=80
VOLUME_STEP=5; BRIGHTNESS_STEP=5   # % per key press
# X11 keyboard: US international with AltGr dead keys (AltGr+' then e = é,
# AltGr+n = ñ; plain ' and " type normally). The console keeps install.sh's KEYMAP.
# swap_lalt_lwin: the left Alt key sends Super and the left Win key sends Alt.
# Left only, so the right Alt stays AltGr for the accents.
X11_LAYOUT=us; X11_VARIANT=altgr-intl; X11_OPTIONS=altwin:swap_lalt_lwin
# Fonts: UI (GTK, notifications, lock screen, default sans-serif) and monospace
# (terminal, code, i3 tabs and bar, rofi).
# Sizes in points: 10.5 pt = 14 px at 96 dpi.
UI_FONT="Source Sans 3";       UI_FONT_SIZE=10.5
MONO_FONT="Iosevka Nerd Font"; MONO_FONT_SIZE=11
ICON_THEME=Papirus-Dark   # GTK icons (from papirus-icon-theme)
GIT_DEFAULT_BRANCH=master

# --- Helpers ------------------------------------------------------------------
msg()  { printf '\n\e[1;34m==>\e[0m \e[1m%s\e[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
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
valid_email() { [[ $1 =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]; }

# Write a file only if it doesn't exist yet: never clobber the user's config
# HF_OVERWRITE=1: rewrite them anyway, keeping the old one as FILE.hflinux-bak
# (for testing a newer setup.sh on an already set up system).
write_once() {
  local file=$1
  if [[ -e $file ]]; then
    if [[ ${HF_OVERWRITE-} != 1 ]]; then info "Exists, left untouched: ${file/#$HOME/\~}"; cat >/dev/null; return; fi
    cp -a "$file" "$file.hflinux-bak"
  fi
  mkdir -p "$(dirname "$file")"
  cat >"$file"
  info "Created ${file/#$HOME/\~}"
}
# Same, for system files (mode 0644, written with sudo)
sudo_write_once() {
  local file=$1
  if [[ -e $file ]]; then
    if [[ ${HF_OVERWRITE-} != 1 ]]; then info "Exists, left untouched: $file"; cat >/dev/null; return; fi
    sudo cp -a "$file" "$file.hflinux-bak"
  fi
  sudo install -Dm644 /dev/stdin "$file"
  info "Created $file"
}

# First byte of an EFI global variable (efivar = 4-byte attrs + value)
efivar() {
  local f=/sys/firmware/efi/efivars/$1-8be4df61-93ca-11d2-aa0d-00e098032b8c
  if [[ -r $f ]]; then od -An -t u1 -j4 -N1 "$f" | tr -d ' '; fi
}
# pam_append FILE TYPE LINE: add LINE to a PAM file right after its last TYPE
# (auth, session...) line, or at the end if there is none. Idempotent.
pam_append() {
  local file=$1 type=$2 line=$3 tmp
  grep -qxF "$line" "$file" && return
  tmp=$(mktemp)
  awk -v t="$type" -v l="$line" '
    { a[NR] = $0; if ($1 == t) last = NR }
    END { for (i = 1; i <= NR; i++) { print a[i]; if (i == last) print l }
          if (!last) print l }' "$file" >"$tmp"
  sudo install -m 0644 "$tmp" "$file"
  rm -f "$tmp"
}

# A slow or broken mirror makes pacman abort the whole transaction ("failed to
# retrieve some files"). Retry: what was already downloaded stays in the cache.
pacman_retry() {
  local i
  for i in 1 2 3; do
    sudo pacman "$@" && return 0
    if (( i < 3 )); then warn "pacman failed (attempt $i/3), retrying in 15 s..."; sleep 15; fi
  done
  die "pacman failed 3 times (mirror or network trouble?). Re-run setup.sh: it resumes where it stopped."
}

secure_boot_on() { [[ $(efivar SecureBoot) == 1 && $(efivar SetupMode) == 0 ]]; }
root_is_luks() { [[ $(lsblk -dno TYPE "$(findmnt -no SOURCE /)") == crypt ]]; }
has_tpm2() { systemd-analyze has-tpm2 &>/dev/null; }
valid_fw() { [[ $1 =~ ^[cfq]$ ]]; }
ok()  { printf '  \e[1;32m[ok]\e[0m %s\n' "$*"; }
bad() { printf '  \e[1;33m[!!]\e[0m %s\n' "$*"; }
REBOOT_WHY=()   # filled by steps whose changes only apply after a reboot

# Where the machine stands before anything runs. The one thing worth stopping
# for: LUKS + TPM present but Secure Boot off. step_tpm would skip, and enabling
# Secure Boot later means another BIOS visit plus a re-run.
preflight() {
  msg "Status"
  local luks=0 tpm=0 sb=0
  root_is_luks && luks=1
  has_tpm2 && tpm=1
  secure_boot_on && sb=1
  if ((luks)); then ok "LUKS: root is encrypted"; else ok "LUKS: root not encrypted, TPM unlock not needed"; fi
  if ((sb)); then
    ok "Secure Boot: on"
  elif [[ $(efivar SetupMode) == 1 ]]; then
    bad "Secure Boot: firmware still in Setup Mode (no keys enrolled, install.sh skipped it)"
  else
    bad "Secure Boot: off. BIOS: enable Secure Boot (keep the enrolled keys)"
  fi
  if ((tpm)); then ok "TPM 2.0: found"; else bad "TPM 2.0: not found, no LUKS auto-unlock"; fi
  if ((luks && tpm && !sb)); then
    echo "       Without Secure Boot the TPM unlock step is skipped (it's bound to PCR 7)."
    ask HF_FIRMWARE "Continue anyway (c), reboot into firmware setup (f) or quit (q)?" "" valid_fw
    case $HF_FIRMWARE in
      f) systemctl reboot --firmware-setup \
           || die "This firmware can't be rebooted into setup. Reboot and enter it manually."
         exit 0 ;;
      q) die "Aborted." ;;
    esac
  fi
}

# After everything: reboot if something needs it, otherwise just log in again
next_steps() {
  [[ -d /usr/lib/modules/$(uname -r) ]] || REBOOT_WHY+=("kernel updated")
  if (( ${#REBOOT_WHY[@]} )); then
    local why; why=$(printf '%s, ' "${REBOOT_WHY[@]}")
    printf '\n  \e[1;33mReboot required\e[0m (%s): sudo reboot\n' "${why%, }"
    echo "  After the reboot, log in on tty1: i3 starts automatically."
  else
    echo
    echo "  Log out and back in on tty1 (or reboot): i3 starts automatically."
  fi
}
is_vbox() { [[ $(systemd-detect-virt) == oracle ]]; }

# GPU drivers by PCI vendor of the display controllers. Installing a Vulkan
# driver explicitly also stops pacman from picking nvidia-utils (first in the
# list) for apps that need any vulkan-driver (e.g. zed).
gpu_packages() {
  local gpus p=()
  gpus=$(lspci -nn | grep -E '\[03(00|02|80)\]' || true)
  [[ $gpus == *'[8086:'* ]] && p+=(vulkan-intel intel-media-driver)   # Intel
  [[ $gpus == *'[1002:'* ]] && p+=(vulkan-radeon)                      # AMD
  [[ $gpus == *'[10de:'* ]] && p+=(nvidia-open nvidia-utils)           # NVIDIA
  (( ${#p[@]} )) || p+=(vulkan-swrast)   # VMs and anything else: software Vulkan
  echo "${p[@]}"
}

# --- Steps --------------------------------------------------------------------

# Unlock the LUKS root with the TPM2, bound to PCR 7 (Secure Boot state):
# the TPM only releases the key if the machine booted with Secure Boot on and
# the same keys. The passphrase keeps working as a fallback.
step_tpm() {
  msg "TPM2 auto-unlock"
  local src dev
  src=$(findmnt -no SOURCE /)
  if ! root_is_luks; then info "Root is not encrypted, skipping."; return; fi
  # Backing partition of the dm-crypt mapping (e.g. /dev/sda2)
  dev=$(sudo cryptsetup status "${src##*/}" | awk '$1 == "device:" {print $2}')
  [[ -b $dev ]] || die "Could not find the LUKS partition behind $src."

  if ! has_tpm2; then info "No usable TPM2, skipping."; return; fi
  if ! secure_boot_on; then
    warn "Secure Boot is not active. Enable it in the BIOS and re-run setup.sh."
    warn "(TPM unlock bound to PCR 7 is only meaningful with Secure Boot on.)"
    return
  fi

  # Capture first: `| grep -q` closes the pipe early and cryptsetup then spills
  # the rest of the dump to stderr (into the log)
  if [[ $(sudo cryptsetup luksDump "$dev" 2>/dev/null) == *systemd-tpm2* ]]; then
    info "TPM2 already enrolled on $dev."
  else
    info "Enter the LUKS passphrase to authorize the TPM2 enrollment on $dev:"
    sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 "$dev"
  fi

  if ! grep -q 'tpm2-device=auto' /etc/kernel/cmdline; then
    sudo sed -i 's/$/ rd.luks.options=tpm2-device=auto/' /etc/kernel/cmdline
    sudo mkinitcpio -P   # rebuilds the UKIs; sbctl's hook re-signs them
    REBOOT_WHY+=("TPM unlock enrolled")
  fi
  info "Done. Boot unlocks without the passphrase."
}

step_repos() {
  msg "Extra pacman repos"
  if grep -q '^\[sublime-text\]' /etc/pacman.conf; then
    info "sublime-text repo already configured."
    return
  fi
  local key; key=$(mktemp)
  curl -fsSLo "$key" https://download.sublimetext.com/sublimehq-pub.gpg
  sudo pacman-key --add "$key"
  sudo pacman-key --lsign-key "$SUBLIME_KEY"
  rm -f "$key"
  printf '\n[sublime-text]\nServer = %s\n' "$SUBLIME_REPO" | sudo tee -a /etc/pacman.conf >/dev/null
  info "Added the sublime-text repo."
}

# Rank mirrors before the big download (a stalled mirror has broken it more
# than once), and weekly afterwards via reflector.timer. Worldwide, no country
# filter: the 10 fastest of the 20 most recently synced HTTPS mirrors.
step_mirrors() {
  msg "Mirrors (reflector)"
  # -Syu, not -S: step_repos may have just added [sublime-text], whose
  # database doesn't exist until the next sync (and -Sy alone = partial upgrade).
  pacman_retry -Syu --needed --noconfirm reflector
  local conf=/etc/xdg/reflector/reflector.conf
  if ! grep -q '^# hflinux' "$conf" 2>/dev/null; then
    sudo install -Dm644 /dev/stdin "$conf" <<'EOF'
# hflinux: the 10 fastest of the 20 most recently synced HTTPS mirrors
--save /etc/pacman.d/mirrorlist
--protocol https
--latest 20
--sort rate
--number 10
EOF
  fi
  if sudo systemctl start reflector.service; then
    info "Mirrors ranked: $(grep -c '^Server' /etc/pacman.d/mirrorlist) in /etc/pacman.d/mirrorlist"
  else
    warn "reflector failed, keeping the current mirrorlist."
  fi
}

step_packages() {
  msg "Packages (pacman)"
  local extra=()
  read -ra extra <<<"$(gpu_packages)"
  info "GPU drivers: ${extra[*]}"
  is_vbox && extra+=(virtualbox-guest-utils)
  pacman_retry -Syu --needed --noconfirm "${PACMAN_PACKAGES[@]}" "${extra[@]}"
}

step_aur() {
  msg "AUR ($AUR_HELPER)"
  if ! command -v yay >/dev/null; then
    local tmp; tmp=$(mktemp -d)
    git clone --depth 1 "https://aur.archlinux.org/$AUR_HELPER.git" "$tmp"
    # -r: drop make deps afterwards (pacman's go; ours is /usr/local/go, see step_languages)
    (cd "$tmp" && makepkg -sirc --noconfirm)
    rm -rf "$tmp"
  fi
  yay -S --needed --noconfirm --answerdiff None --answerclean None --removemake "${AUR_PACKAGES[@]}"
}

# One helper for the i3 config's bar, OSD, screenshot and layout bindings.
# It's program code, not user config: reinstalled on every run.
install_desktop_helper() {
  {
    echo '#!/bin/bash'
    echo "VOLUME_STEP=$VOLUME_STEP BRIGHTNESS_STEP=$BRIGHTNESS_STEP"
    cat <<'EOF'
# hflinux-desktop - helpers for the i3 config (installed by hflinux setup.sh)
#   status          i3bar status line: i3status + screen brightness
#   osd ACTION      volume-up|volume-down|volume-mute|brightness-up|brightness-down
#   shot MODE       region-clip|region-file|full-file
#   save-layout     save the connected monitors' layout as an autorandr profile
#   power           menu: lock, suspend, log out, reboot, power off
#   keys            list of the keyboard shortcuts (type to filter, Esc closes)
#   switch [app]    window switcher (Mod+Tab; app: Mod+`), see switch_window
#   focus-history   window focus logger for switch (started by the i3 config)
#   wallpaper next|prev|new|theme|show
#                   wallpapers from wallhaven.cc on a theme: next (downloads a
#                   new one after the newest), previous, new, change the theme,
#                   show the current one in the file manager
set -u

brightness() { brightnessctl -m -c backlight 2>/dev/null | cut -d, -f4 | tr -d %; }
# First channel's volume (pactl prints one per channel)
volume() { pactl get-sink-volume @DEFAULT_SINK@ 2>/dev/null | grep -o '[0-9]\+%' | head -n1 | tr -d %; }
muted() { [[ $(pactl get-sink-mute @DEFAULT_SINK@ 2>/dev/null) == *yes ]]; }
# dunst draws int:value as a bar; the stack tag replaces the previous OSD
osd() { notify-send -a osd -u low -t 1500 -h string:x-dunst-stack-tag:osd -h "int:value:$2" "$1"; }

# --- Wallpaper ---------------------------------------------------------------
# Images from wallhaven.cc's public API (no key): safe-for-work, "general"
# category, 4K (3840x2160) or, if the theme has none, at least 1920x1080 in 16:9.
# Downloads go to ~/Pictures/Wallpapers; the theme and the order they were
# downloaded in (for next/previous) live in ~/.config/hflinux. Setting one
# writes ~/.fehbg, which autorandr's postswitch runs at login (from i3) and on hotplug.
wall_init() {
  WALL_DIR=$(xdg-user-dir PICTURES)/Wallpapers
  WALL_STATE=${XDG_CONFIG_HOME:-$HOME/.config}/hflinux
  WALL_HIST=$WALL_STATE/wallpaper-history
  mkdir -p "$WALL_DIR" "$WALL_STATE"
  touch "$WALL_HIST"
}
wall_lock() {   # one at a time: a key press during a download is ignored
  exec 9>"${XDG_RUNTIME_DIR:-/tmp}/hflinux-wallpaper.lock"
  flock -n 9 || exit 0
}
wall_theme_get() { cat "$WALL_STATE/wallpaper-theme" 2>/dev/null || true; }
# wall_note ICON TITLE [BODY]: notification (stdout when there's no X, e.g. setup.sh)
wall_note() {
  local icon=$1 a=(); shift
  [[ -z $icon ]] || a=(-i "$icon")
  if [[ -n ${DISPLAY-} ]]; then
    notify-send -a wallpaper -u low -h string:x-dunst-stack-tag:wallpaper "${a[@]}" "$@"
  else
    printf '%s\n' "$*"
  fi
}
wall_fail() { wall_note "" "Wallpaper" "$1"; exit 1; }
# Downloaded wallpapers still on disk, oldest first
wall_list() {
  local n
  while IFS= read -r n; do [[ -f $WALL_DIR/$n ]] && printf '%s\n' "$n"; done <"$WALL_HIST"
}
# First image in ~/.fehbg (feh writes: feh --no-fehbg --bg-fill '/path/img.jpg')
wall_current() { sed -n "s/.*--bg-[a-z]* '\([^']*\)'.*/\1/p" ~/.fehbg 2>/dev/null | head -n1; }
wall_set() {   # wall_set NAME POSITION
  local f=$WALL_DIR/$1
  printf "#!/bin/sh\nfeh --no-fehbg --bg-fill '%s'\n" "$f" >~/.fehbg
  chmod +x ~/.fehbg
  [[ -z ${DISPLAY-} ]] || ~/.fehbg
  wall_note "$f" "Wallpaper $2" "$(wall_theme_get)"
}
wall_search() {   # wall_search QUERY FILTER PAGE
  curl -fsS --max-time 20 \
    "https://wallhaven.cc/api/v1/search?q=$1&categories=100&purity=100&sorting=relevance&$2&page=$3"
}
# Download a wallpaper on the theme that isn't on disk yet: a random one from
# a random page among the 10 most relevant ones
wall_new() {
  local theme q res json first last page id url name tmp n
  theme=$(wall_theme_get)
  if [[ -z $theme ]]; then wall_theme; return; fi
  q=$(jq -rn --arg q "$theme" '$q | @uri')
  wall_note "" "Wallpaper" "Looking for a new '$theme' wallpaper..."
  for res in 'resolutions=3840x2160' 'atleast=1920x1080&ratios=16x9'; do
    first=$(wall_search "$q" "$res" 1) || wall_fail "Could not reach wallhaven.cc"
    last=$(jq -r '.meta.last_page' <<<"$first" 2>/dev/null) || true
    [[ $last =~ ^[0-9]+$ ]] || wall_fail "Unexpected answer from wallhaven.cc"
    [[ $(jq -r '.data | length' <<<"$first") != 0 ]] || continue
    for page in $(shuf -i "1-$(( last < 10 ? last : 10 ))"); do
      if (( page == 1 )); then json=$first
      else json=$(wall_search "$q" "$res" "$page") || wall_fail "Could not reach wallhaven.cc"; fi
      while read -r id url; do
        [[ -n $url ]] || continue
        compgen -G "$WALL_DIR/wallhaven-$id.*" >/dev/null && continue   # already have it
        name=${url##*/}; tmp=$WALL_DIR/.$name.part
        if ! curl -fsS --max-time 180 -o "$tmp" "$url"; then
          rm -f "$tmp"; wall_fail "Download failed: $url"
        fi
        mv "$tmp" "$WALL_DIR/$name"
        printf '%s\n' "$name" >>"$WALL_HIST"
        n=$(wall_list | wc -l)
        wall_set "$name" "$n/$n"
        return
      done < <(jq -r '.data[] | "\(.id) \(.path)"' <<<"$json" | shuf)
    done
  done
  wall_fail "No new wallpapers found for '$theme'. Try another theme."
}
# wall_step 1 = next (a new download after the newest), -1 = previous
wall_step() {
  local list cur i idx=-1 n
  mapfile -t list < <(wall_list)
  n=${#list[@]}
  cur=$(wall_current)
  for i in "${!list[@]}"; do [[ $WALL_DIR/${list[i]} == "$cur" ]] && idx=$i; done
  if (( $1 < 0 )); then
    if (( idx > 0 )); then i=$(( idx - 1 ))
    elif (( idx < 0 && n > 0 )); then i=$(( n - 1 ))   # e.g. one picked with azote
    else wall_note "" "Wallpaper" "No previous wallpaper"; return; fi
  else
    if (( idx >= 0 && idx < n - 1 )); then i=$(( idx + 1 )); else wall_new; return; fi
  fi
  wall_set "${list[i]}" "$(( i + 1 ))/$n"
}
# Ask for a new theme in a rofi box (pre-filled with the current one), then
# download a wallpaper on it
wall_theme() {
  local new
  new=$(rofi -dmenu -l 0 -filter "$(wall_theme_get)" -theme-str \
          'mainbox { children: [ inputbar ]; } entry { placeholder: "Wallpaper theme, e.g. mountains"; }' \
          </dev/null) || return 0
  new=$(sed 's/^[[:space:]]*//; s/[[:space:]]*$//' <<<"$new")
  [[ -n $new ]] || return 0
  printf '%s\n' "$new" >"$WALL_STATE/wallpaper-theme"
  wall_new
}
# Open the file manager on the current wallpaper's folder with it selected
# (org.freedesktop.FileManager1, which thunar provides)
wall_show() {
  local cur uri
  cur=$(wall_current)
  if [[ ! -f $cur ]]; then xdg-open "$WALL_DIR"; return; fi
  uri=file://$(jq -rn --arg p "$cur" '$p | split("/") | map(@uri) | join("/")')
  gdbus call --session --dest org.freedesktop.FileManager1 \
    --object-path /org/freedesktop/FileManager1 \
    --method org.freedesktop.FileManager1.ShowItems "['$uri']" "" >/dev/null 2>&1 ||
    xdg-open "${cur%/*}"
}

# --- Window switcher (Mod+Tab) ----------------------------------------------
# i3 keeps the focus order per container only (and _NET_CLIENT_LIST_STACKING
# is its render order), so focus-history, started from the i3 config, logs
# every window focus: X window ids, most recent first.
FOCUS_HIST=${XDG_RUNTIME_DIR:-/tmp}/hflinux-focus-history
focus_history() {
  exec 9>"$FOCUS_HIST.lock"
  flock -n 9 || exit 0   # one logger, also across i3 restarts
  touch "$FOCUS_HIST"
  while i3-msg -t get_version >/dev/null 2>&1; do   # i3 restart: subscribe again
    # The window focused now first: no event comes until focus moves
    { i3-msg -t get_tree | jq -r '.. | select(.focused? == true) | .window // empty'
      i3-msg -t subscribe -m '["window"]' 2>/dev/null |
        jq --unbuffered -r 'select(.change == "focus") | .container.window // empty'
    } | while read -r id; do
        { echo "$id"; grep -vx "$id" "$FOCUS_HIST" | head -n 200; } >"$FOCUS_HIST.tmp"
        mv "$FOCUS_HIST.tmp" "$FOCUS_HIST"
      done
    sleep 1
  done
}
# Rofi only sees a key release if it saw the press, and Mod was pressed before
# it started, so it can't tell when Mod goes up. This polls Mod (Mod4 = Super)
# while rofi runs and, while it's up, taps Super_L every 50 ms: rofi accepts on
# that. No waiting for rofi's keyboard grab: with a quick Mod+Tab, Mod can be
# up while i3 still grabs the keyboard (Tab held), and a grab check can't tell
# whose grab it is. Taps that miss rofi go to i3 or an app, where a lone Super
# tap does nothing.
switch_wait_mod_release() {   # switch_wait_mod_release ROFI_PID
  python3 - "$1" <<'PY'
import sys, time
from Xlib import X, XK, display
from Xlib.ext import xtest
stat = "/proc/%s/stat" % sys.argv[1]
def rofi_running():   # rofi stays a zombie until the shell waits for it
    try:
        with open(stat) as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False
d = display.Display()
root = d.screen().root
key = d.keysym_to_keycode(XK.string_to_keysym("Super_L"))
while rofi_running():
    if root.query_pointer().mask & X.Mod4Mask:
        time.sleep(0.01)
    else:
        xtest.fake_input(d, X.KeyPress, key)
        xtest.fake_input(d, X.KeyRelease, key)
        d.sync()
        time.sleep(0.05)
PY
}
# Windows on every workspace and monitor, most recently focused first, the
# first one (the previous window) selected. With Mod held: typing filters
# (each word a substring, keeps that order; Backspace erases), Tab moves
# down, Shift up, releasing Mod focuses the selected one (i3 switches
# workspace and monitor), Esc cancels. The focused window isn't listed: rofi selects the first match
# after every keystroke, which must not be the window you're in. Scratchpad
# windows are left out.
# switch_window app: only the focused window's program (same WM_CLASS class),
# like Cmd+` on a Mac (Mod+`; ` moves down too).
switch_window() {
  local app=false ids=() labels=() id label sel
  [[ ${1-} == app ]] && app=true
  exec 9>"$FOCUS_HIST.switch.lock"
  flock -n 9 || exit 0   # a second Tab before rofi has the keyboard
  touch "$FOCUS_HIST"
  while IFS=$'\t' read -r id label; do ids+=("$id"); labels+=("$label"); done < <(
    i3-msg -t get_tree | jq -r --rawfile h "$FOCUS_HIST" --argjson app "$app" '
      ($h | split("\n") | map(select(. != "")) | to_entries
          | map({key: .value, value: .key}) | from_entries) as $rank
      | [.nodes[] | select(.name != "__i3") | .nodes[] | select(.type == "con")
         | .nodes[] | .name as $ws | recurse(.nodes[], .floating_nodes[])
         | select(.window != null)
         | {id: .window, focused, ws: $ws, class: (.window_properties.class // ""),
            title: (.name // "" | gsub("\\s+"; " "))}]
      | (map(select(.focused)) | first.class) as $cur
      | map(select(.focused | not))
      | if $app then map(select(.class == $cur)) else . end
      | map(.label = if $app then "\(.ws)   \(.title)" else "\(.ws)   \(.class)   \(.title)" end)
      | sort_by($rank[.id | tostring] // 1e9)
      | .[] | "\(.id)\t\(.label)"')
  (( ${#ids[@]} )) || exit 0
  # The launcher's box, wider for window titles. Mod is held, so every key
  # arrives with Super: Backspace needs its own binding (letters type as is).
  # No -no-custom: accepting with no match prints -1 and closes; with
  # -no-custom rofi would stay open. -no-sort: matches keep the recent-first
  # order; with that, fuzzy matching put loose hits first ("disc" matched a
  # browser title with d..i..s..c in it before Discord), so words as substrings.
  sel=$(printf '%s\n' "${labels[@]}" |
        rofi -dmenu -format i -i -no-sort -matching normal \
          -kb-accept-entry '!Super_L,Return,KP_Enter' \
          -kb-remove-char-back 'BackSpace,Super+BackSpace,Shift+BackSpace' \
          -kb-row-down 'Super+Tab,Super+grave,Down,Super+Down' -kb-row-up 'Super+Shift_L,Super+Shift_R,Up,Super+Up' \
          -kb-element-next '' -kb-element-prev '' -kb-cancel 'Escape,Super+Escape' \
          -theme-str 'window { width: 45em; }' &
        switch_wait_mod_release $! >/dev/null 2>&1
        wait $!) || exit 0
  [[ $sel =~ ^[0-9]+$ ]] && i3-msg -q "[id=${ids[sel]}] focus"
}

case ${1-} in
  switch) switch_window "${2-}" ;;
  focus-history) focus_history ;;
  status)
    # i3status has no brightness module: its volume format ends in @BR@
    i3status | while IFS= read -r line; do
      b=$(brightness)
      printf '%s\n' "${line//@BR@/${b:+ | 󰖨  $b%}}"
    done ;;
  osd)
    case ${2-} in
      volume-up)
        pactl set-sink-mute @DEFAULT_SINK@ 0
        pactl set-sink-volume @DEFAULT_SINK@ "+$VOLUME_STEP%"
        v=$(volume); if [[ -n $v ]] && (( v > 100 )); then pactl set-sink-volume @DEFAULT_SINK@ 100%; fi ;;
      volume-down) pactl set-sink-volume @DEFAULT_SINK@ "-$VOLUME_STEP%" ;;
      volume-mute) pactl set-sink-mute @DEFAULT_SINK@ toggle ;;
      brightness-up) brightnessctl -q -c backlight set "$BRIGHTNESS_STEP%+" ;;
      brightness-down) brightnessctl -q -c backlight --min-value=1 set "$BRIGHTNESS_STEP%-" ;;
      *) echo "usage: hflinux-desktop osd volume-up|volume-down|volume-mute|brightness-up|brightness-down" >&2; exit 2 ;;
    esac
    case $2 in
      volume-*) v=$(volume)
                if muted; then osd "Volume: mute" "${v:-0}"; else osd "Volume: ${v:-?}%" "${v:-0}"; fi ;;
      brightness-*) b=$(brightness); [[ -z $b ]] || osd "Brightness: $b%" "$b" ;;
    esac
    pkill -USR1 -x i3status ;;   # redraw the bar now
  shot)
    dir=$(xdg-user-dir PICTURES)/Screenshots
    file=$dir/$(date +%Y-%m-%d_%H-%M-%S).png
    case ${2-} in
      region-clip)
        tmp=${XDG_RUNTIME_DIR:-/tmp}/hflinux-shot.png
        maim -s -u "$tmp" && xclip -selection clipboard -t image/png -i "$tmp" &&
          notify-send -a screenshot -u low "Screenshot copied to the clipboard" ;;
      region-file) mkdir -p "$dir" && maim -s -u "$file" &&
          notify-send -a screenshot -u low "Screenshot saved" "${file/#$HOME/\~}" ;;
      full-file) mkdir -p "$dir" && maim -u "$file" &&
          notify-send -a screenshot -u low "Screenshot saved" "${file/#$HOME/\~}" ;;
      *) echo "usage: hflinux-desktop shot region-clip|region-file|full-file" >&2; exit 2 ;;
    esac ;;
  save-layout)
    # Profile name: connected outputs + a short hash of their EDIDs, so another
    # monitor on the same port gets its own profile
    fp=$(autorandr --fingerprint) || exit 1
    name=$(awk '{print $1}' <<<"$fp" | sort | paste -sd+ -)-$(md5sum <<<"$fp" | cut -c1-6)
    if autorandr --save "$name" --force >/dev/null; then
      notify-send -a autorandr "Monitor layout saved" "$name (applied automatically when these monitors are connected)"
    else
      notify-send -a autorandr -u critical "Could not save the monitor layout"
    fi ;;
  power)
    # The launcher's box, narrower and without the input line; Esc cancels
    choice=$(printf '%s\n' Lock Suspend 'Log out' Reboot 'Power off' |
             rofi -dmenu -i -no-custom -theme-str \
               'window { width: 14em; } mainbox { children: [ listview ]; } listview { lines: 5; }') || exit 0
    case $choice in
      Lock) loginctl lock-session ;;
      Suspend) systemctl suspend ;;
      'Log out') i3-msg -q exit ;;
      Reboot) systemctl reboot ;;
      'Power off') systemctl poweroff ;;
    esac ;;
  keys)
    # Mod = the physical left Alt key (it sends Super). Keep in sync with the
    # i3 config written by setup.sh and with README's Keys section.
    rofi -dmenu -i -no-custom \
      -theme-str 'window { width: 46em; } listview { lines: 35; }' \
      >/dev/null <<'KEYS' || true
Mod = left Alt
Mod+Space            launcher: apps + lock, suspend, log out, reboot,
                     power off, keyboard shortcuts, save monitor layout,
                     wallpaper (next, previous, theme, show in folder)
Mod+Enter            terminal
Mod+Shift+Q          close window
Mod+Arrows           focus window
Mod+Shift+Arrows     move window
Mod+1..0             go to workspace
Mod+Shift+1..0       move window to workspace and go there
Mod+Tab              switch window, all workspaces and monitors (Mod
                     held: type to filter, Tab down, Shift up, release
                     Mod to go, Esc cancels)
Mod+`                same, only the current program's windows
Mod+Ctrl+Arrows      move workspace to the monitor in that direction
Mod+H / Mod+V        next window: split horizontally / vertically
Mod+W / Mod+S        layout tabbed / stacked
Mod+E                layout split (toggle direction)
Mod+F                fullscreen
Mod+Shift+Space      floating on/off
Mod+D                focus tiling <-> floating
Mod+A                focus parent
Mod+R                resize mode (arrows, Esc to leave)
Mod+Shift+Minus      send window to scratchpad
Mod+Minus            show scratchpad
Mod+L                lock screen
Mod+Shift+E          power menu
Mod+Shift+M          save monitor layout (set it with arandr first)
Mod+] / Mod+[        next / previous wallpaper (next after the newest
                     downloads a new one on the theme)
Mod+Shift+W          show the wallpaper in its folder
Mod+Shift+C          reload i3 config
Mod+Shift+R          restart i3
Mod+Shift+/          this list
Print                screenshot region -> clipboard
Shift+Print          screenshot region -> ~/Pictures/Screenshots
Ctrl+Print           screenshot screen -> ~/Pictures/Screenshots
Volume/brightness    5% steps, OSD bar
KEYS
    ;;
  wallpaper)
    wall_init
    case ${2-} in
      next) wall_lock; wall_step 1 ;;
      prev) wall_lock; wall_step -1 ;;
      new) wall_lock; wall_new ;;
      theme) wall_lock; wall_theme ;;
      show) wall_show ;;
      *) echo "usage: hflinux-desktop wallpaper next|prev|new|theme|show" >&2; exit 2 ;;
    esac ;;
  *) echo "usage: hflinux-desktop status | osd ACTION | shot MODE | save-layout | power | keys | switch [app] | focus-history | wallpaper ACTION" >&2; exit 2 ;;
esac
EOF
  } | sudo install -m 0755 /dev/stdin /usr/local/bin/hflinux-desktop
  info "Installed /usr/local/bin/hflinux-desktop"

  # Launcher entries (rofi drun, $mod+space) for the power actions and the
  # shortcut list, so typing "susp" or "shortc" finds them. Rewritten every run.
  local dir=/usr/local/share/applications name exec keywords
  sudo mkdir -p "$dir"
  sudo rm -f "$dir"/hflinux-*.desktop
  while IFS='|' read -r name exec keywords; do
    printf '[Desktop Entry]\nType=Application\nName=%s\nExec=%s\nKeywords=%s\nTerminal=false\n' \
      "$name" "$exec" "$keywords" |
      sudo install -m 0644 /dev/stdin "$dir/hflinux-$(tr 'A-Z ' 'a-z-' <<<"$name").desktop"
  done <<'EOF'
Lock screen|loginctl lock-session|lock;
Suspend|systemctl suspend|sleep;
Log out|i3-msg -q exit|logout;exit;
Reboot|systemctl reboot|restart;
Power off|systemctl poweroff|shutdown;poweroff;
Keyboard shortcuts|hflinux-desktop keys|shortcuts;keys;help;
Save monitor layout|hflinux-desktop save-layout|autorandr;display;screen;
Next wallpaper|hflinux-desktop wallpaper next|background;
Previous wallpaper|hflinux-desktop wallpaper prev|background;
Wallpaper theme|hflinux-desktop wallpaper theme|background;
Show wallpaper in folder|hflinux-desktop wallpaper show|background;
EOF
  info "Launcher entries: lock, suspend, log out, reboot, power off, shortcuts, save layout, wallpaper"
}

# Messages show paths as "~/...": the tilde is meant literally there.
# shellcheck disable=SC2088
step_desktop() {
  msg "Desktop: i3 + startx on tty1"
  # i3's stock config (skips the first-run wizard), changed only where needed:
  #  - every Mod1 (Alt) becomes $I3_MOD
  #  - mod+l (stock: focus up, also on mod+Up) becomes "lock screen"
  #  - the stock xss-lock + i3lock line is replaced: the locker is xsecurelock
  #    (black screen, a plain text password prompt)
  #  - mod+space (stock: focus mode_toggle) opens the launcher; mod+d (stock:
  #    dmenu) takes over focus mode_toggle
  #  - mod+Shift+e (stock: i3-nagbar "exit i3?") opens the power menu
  #  - mod+Shift+1..0 (move window to workspace) also goes there: focus follows
  #    the window (stock: you stay behind)
  #  - volume keys (stock: pactl) and the bar's status_command go through
  #    hflinux-desktop, for the OSD and the brightness in the bar
  #  - the bar sits at the top, its tray on the primary output (otherwise i3bar
  #    may put it on an external monitor)
  #  - i3 (tabs and bar) uses the monospace font: the bar's Nerd Font icons
  #    overlapped the text when reached by fallback from the UI font
  # Tray apps (nm-applet, blueman) start through the stock config's `dex --autostart`.
  install_desktop_helper
  {
    # The stock config binds focus up as `$mod+$up`, with `set $up l`
    sed -e "s/\bMod1\b/$I3_MOD/g" -e "/^bindsym \(\$mod\|$I3_MOD\)+\(l\|\$up\) /d" \
        -e "/^bindsym \(\$mod\|$I3_MOD\)+\(d\|space\|Shift+e\) /d" \
        -e '/^bindsym XF86Audio\(RaiseVolume\|LowerVolume\|Mute\) /d' \
        -e 's/^\(bindsym .* move container to workspace number \([$]ws[0-9]*\)\)$/\1; workspace number \2/' \
        -e "s/^\([[:space:]]*\)status_command i3status\$/\1status_command hflinux-desktop status\n\1position top\n\1tray_output primary/" \
        -e '/^exec .*xss-lock/d' -e "s/^font pango:.*/font pango:monospace $MONO_FONT_SIZE/" /etc/i3/config
    cat <<EOF

# --- hflinux --------------------------------------------------------------
# New workspaces open tabbed (windows as a list of tabs).
# Switch per container: $I3_MOD+w tabbed, $I3_MOD+s stacked, $I3_MOD+e split.
workspace_layout tabbed
# Lock screen: lock-session makes xss-lock run xsecurelock (also on suspend).
# COMPOSITE_OBSCURER=0: its backup window ("INCOMPATIBLE COMPOSITOR, PLEASE
# FIX!", white) flashed while picom faded the lock screen out on unlock
exec --no-startup-id xss-lock --transfer-sleep-lock -- env XSECURELOCK_FONT="$UI_FONT:size=$UI_FONT_SIZE" XSECURELOCK_COMPOSITE_OBSCURER=0 xsecurelock
bindsym $I3_MOD+l exec --no-startup-id loginctl lock-session
# Wallpaper: ~/.fehbg, written by hflinux-desktop wallpaper or by azote (via feh).
# Run through the autorandr hook, which ends with ~/.fehbg: autorandr skips the
# hook at login when the layout is unchanged, and the color depth must apply
exec --no-startup-id ~/.config/autorandr/postswitch
# Next / previous wallpaper on the theme (wallhaven.cc), show it in its folder
bindsym $I3_MOD+bracketright exec --no-startup-id hflinux-desktop wallpaper next
bindsym $I3_MOD+bracketleft exec --no-startup-id hflinux-desktop wallpaper prev
bindsym $I3_MOD+Shift+w exec --no-startup-id hflinux-desktop wallpaper show
# Polkit agent: password prompt when a GUI app needs admin rights
exec --no-startup-id /usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1
# USB drives: automount + tray icon (picom starts via its xdg autostart file)
exec --no-startup-id udiskie --tray
# Launcher (Spotlight-like): apps by name, fuzzy search; Ctrl+Tab switches to
# commands / open windows. Focus tiling <-> floating moved to $I3_MOD+d.
# -no-custom: Enter with no match does nothing (rofi would run the typed text
# and, if there's no such command, show an error that ignores keys for ~2 s)
bindsym $I3_MOD+space exec --no-startup-id rofi -show drun -no-custom
bindsym $I3_MOD+d focus mode_toggle
# mod+Tab (like Alt+Tab on Windows): windows of every workspace and monitor,
# most recent first; focus-history logs the order it needs
exec --no-startup-id hflinux-desktop focus-history
bindsym $I3_MOD+Tab exec --no-startup-id hflinux-desktop switch
# mod+grave (the key left of 1, like Cmd+grave on a Mac): the same, only the
# focused program's windows
bindsym $I3_MOD+grave exec --no-startup-id hflinux-desktop switch app
# mod+Ctrl+arrows: move the current workspace to the monitor in that direction
# (mod+arrows focuses windows, mod+Shift+arrows moves them)
bindsym $I3_MOD+Ctrl+Left move workspace to output left
bindsym $I3_MOD+Ctrl+Down move workspace to output down
bindsym $I3_MOD+Ctrl+Up move workspace to output up
bindsym $I3_MOD+Ctrl+Right move workspace to output right
# Screenshots: Print = region to clipboard, Shift+Print = region to
# ~/Pictures/Screenshots, Ctrl+Print = whole screen to ~/Pictures/Screenshots
bindsym Print exec --no-startup-id hflinux-desktop shot region-clip
bindsym Shift+Print exec --no-startup-id hflinux-desktop shot region-file
bindsym Ctrl+Print exec --no-startup-id hflinux-desktop shot full-file
# Remember the current monitor layout (arandr first): re-applied automatically
# whenever the same monitors are connected
bindsym $I3_MOD+Shift+m exec --no-startup-id hflinux-desktop save-layout
# Power menu: lock, suspend, log out, reboot, power off (replaces "exit i3?")
bindsym $I3_MOD+Shift+e exec --no-startup-id hflinux-desktop power
# Shortcut list (Mod+?)
bindsym $I3_MOD+Shift+slash exec --no-startup-id hflinux-desktop keys
# Volume and brightness keys: change, show an OSD, refresh the bar
bindsym XF86AudioRaiseVolume exec --no-startup-id hflinux-desktop osd volume-up
bindsym XF86AudioLowerVolume exec --no-startup-id hflinux-desktop osd volume-down
bindsym XF86AudioMute exec --no-startup-id hflinux-desktop osd volume-mute
bindsym XF86MonBrightnessUp exec --no-startup-id hflinux-desktop osd brightness-up
bindsym XF86MonBrightnessDown exec --no-startup-id hflinux-desktop osd brightness-down
# Media keys
bindsym XF86AudioPlay exec --no-startup-id playerctl play-pause
bindsym XF86AudioNext exec --no-startup-id playerctl next
bindsym XF86AudioPrev exec --no-startup-id playerctl previous
EOF
  } | write_once ~/.config/i3/config
  if [[ $I3_MOD != Mod1 ]] && grep -q '\bMod1\b' ~/.config/i3/config; then
    warn "~/.config/i3/config still uses Mod1 (Alt)"
  fi
  if ! grep -q 'hflinux-desktop status' ~/.config/i3/config; then
    warn "~/.config/i3/config: the bar doesn't use hflinux-desktop status (no brightness in the bar)"
  fi

  # Bar: Nerd Font icons (the bar uses the monospace font), no labels. "@BR@" is where hflinux-desktop status puts the
  # screen brightness (i3status has no brightness module).
  write_once ~/.config/i3status/config <<'EOF'
general {
        output_format = "none"
        interval = 5
}

order += "wireless _first_"
order += "ethernet _first_"
order += "battery all"
order += "disk /"
order += "cpu_usage"
order += "memory"
order += "volume master"
order += "tztime local"

wireless _first_ {
        format_up = "󰖩  %essid %quality"
        format_down = "󰖪"
}
ethernet _first_ {
        format_up = "󰈀  %ip"
        format_down = "󰈂"
}
battery all {
        format = "%status  %percentage"
        format_down = "󰂑"
        status_chr = "󰂄"
        status_bat = "󰁹"
        status_full = "󰚥"
        status_idle = "󰚥"
        status_unk = "󰂑"
        integer_battery_capacity = true
        low_threshold = 10
}
disk "/" {
        format = "󰋊  %avail"
}
cpu_usage {
        format = "󰓅  %usage"
}
memory {
        format = "󰍛  %used"
}
volume master {
        format = "󰕾  %volume@BR@"
        format_muted = "󰝟@BR@"
        device = "pulse"
}
tztime local {
        format = "%a %Y-%m-%d %-I:%M %p"
}
EOF

  # Launcher: a small centered box, fuzzy matching, no icons, in the monospace
  # font like i3 (Iosevka Nerd costs rofi ~20 ms more than the UI font)
  write_once ~/.config/rofi/config.rasi <<EOF
configuration {
    modes: "drun,run,window";
    show-icons: false;
    drun-display-format: "{name}";
    matching: "fuzzy";
    sort: true;
    sorting-method: "fzf";
    font: "monospace $MONO_FONT_SIZE";
}
/* Every rule below overrides rofi's built-in theme, which is still applied
   underneath: window padding, a 2px dashed line above the list, alternating
   row colors, its own selection colors, extra inputbar widgets. */
* {
    background-color: #1e1e1e;
    text-color: #bbbbbb;
    border: 0;
    margin: 0;
    padding: 0;
    spacing: 0;
}
window { location: center; anchor: center; width: 30em; padding: 0; border: 1px; border-color: #555555; }
mainbox { children: [ inputbar, listview ]; padding: 0; border: 0; spacing: 0; }
inputbar { children: [ entry ]; padding: 4px 8px; spacing: 0; border: 0 0 1px 0; border-color: #555555; }
entry { text-color: #ffffff; placeholder: ""; }
listview { lines: 8; fixed-height: false; scrollbar: false; padding: 0; border: 0; spacing: 0; }
element { padding: 2px 8px; border: 0; }
element normal.normal, element normal.active, element normal.urgent,
element alternate.normal, element alternate.active, element alternate.urgent {
    background-color: #1e1e1e;
    text-color: #bbbbbb;
}
element selected.normal, element selected.active, element selected.urgent {
    background-color: #3a3a3a;
    text-color: #ffffff;
}
element-text { background-color: inherit; text-color: inherit; highlight: bold; }
/* Messages (e.g. errors): the built-in theme's textbox color is dark blue */
textbox { text-color: #bbbbbb; }
EOF
  if ! i3 -C -c ~/.config/i3/config >/dev/null 2>&1; then
    warn "~/.config/i3/config has errors. Check them with: i3 -C -c ~/.config/i3/config"
  fi

  # Monitors: lay them out with arandr, then `autorandr --save <name>`. autorandr
  # re-applies the matching profile at login (xdg autostart, via dex) and on
  # hotplug (udev rule). This hook sets the color depth and redraws the
  # wallpaper for the new layout; i3 also runs it at login.
  write_once ~/.config/autorandr/postswitch <<'EOF'
#!/bin/sh
# Color depth: the driver's default (the deepest color the screen claims, if it
# fits the link), except for screens listed in FORCE_8BPC, whose deep color
# doesn't work although their EDID claims it. The kernel keeps a list like this
# (EDID_QUIRK_FORCE_8BPC in drm_edid.c); these aren't in it yet.
# An entry is EDID bytes 8-11 (vendor + product) in hex, e.g. for HDMI-1:
#   xrandr --verbose | sed -n '/^HDMI-1 /,/^[^ \t]/p' | sed -n '/EDID:/{n;p}' | cut -c19-26
FORCE_8BPC="
4c2d7a0a  Samsung TV, 2012 (SAM 2682): black at 12 bpc (1080p60, 222.75 MHz)
"
# Both values are set every time: "max bpc" stays on the port when another
# screen is plugged in. It applies at once, no modeset needed.
xrandr --verbose | awk -v list="$FORCE_8BPC" '
  /^[^ \t]/ { out = ($2 == "connected") ? $1 : ""; edid = bpc = 0; next }
  !out { next }
  edid { id[out] = substr($1, 17, 8); edid = 0; next }   # first EDID line
  /^\tEDID:/ { edid = 1; next }
  /^\tmax bpc:/ { bpc = 1; next }
  bpc && /range:/ { gsub(/[^0-9,]/, ""); split($0, r, ","); max[out] = r[2]; bpc = 0 }
  END {
    for (o in max) print o, (id[o] != "" && index(list, "\n" id[o] " ") ? 8 : max[o])
  }
' | while read -r out bpc; do
  xrandr --output "$out" --set "max bpc" "$bpc" 2>/dev/null
done
[ -x ~/.fehbg ] && exec ~/.fehbg
EOF
  chmod +x ~/.config/autorandr/postswitch
  # No saved profile matches the connected monitors -> "default", which points
  # to the built-in "horizontal": every screen on, side by side, at its largest mode
  if [[ ! -e ~/.config/autorandr/default && ! -L ~/.config/autorandr/default ]]; then
    ln -s horizontal ~/.config/autorandr/default
    info "autorandr fallback: horizontal"
  fi

  # Keyboard layout and touchpad, for every X session. Same file localectl
  # set-x11-keymap writes, so `localectl status` shows it.
  sudo_write_once /etc/X11/xorg.conf.d/00-keyboard.conf <<EOF
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "$X11_LAYOUT"
    Option "XkbVariant" "$X11_VARIANT"
    Option "XkbOptions" "$X11_OPTIONS"
EndSection
EOF
  # libinput leaves tap-to-click off by default. Natural scrolling (content
  # follows the fingers, like macOS) on the touchpad only; mice stay as they are.
  sudo_write_once /etc/X11/xorg.conf.d/30-touchpad.conf <<'EOF'
Section "InputClass"
    Identifier "touchpad"
    MatchIsTouchpad "on"
    Driver "libinput"
    Option "Tapping" "on"
    Option "NaturalScrolling" "true"
EndSection
EOF

  # Default apps. Several installed apps claim the same types (zed, VS Code and
  # Sublime all take text/plain; VS Code also takes folders), so set them here.
  write_once ~/.config/mimeapps.list <<EOF
[Default Applications]
x-scheme-handler/http=$BROWSER_APP
x-scheme-handler/https=$BROWSER_APP
text/html=$BROWSER_APP
application/xhtml+xml=$BROWSER_APP
inode/directory=$FILES_APP
text/plain=$EDITOR_APP
text/markdown=$EDITOR_APP
text/x-log=$EDITOR_APP
text/xml=$EDITOR_APP
application/xml=$EDITOR_APP
application/json=$EDITOR_APP
application/yaml=$EDITOR_APP
application/toml=$EDITOR_APP
text/x-python=$EDITOR_APP
text/x-shellscript=$EDITOR_APP
application/x-shellscript=$EDITOR_APP
text/x-csrc=$EDITOR_APP
text/x-chdr=$EDITOR_APP
text/x-go=$EDITOR_APP
text/rust=$EDITOR_APP
text/javascript=$EDITOR_APP
application/javascript=$EDITOR_APP
text/css=$EDITOR_APP
EOF

  write_once ~/.xinitrc <<'EOF'
#!/bin/sh
# Alacritty (winit) scales by the panel's physical DPI on X11, so on a laptop
# screen its text came out bigger than everything else; keep it at 1x
export WINIT_X11_SCALE_FACTOR=1
# Pass DISPLAY etc. to systemd user services (dunst, keyring and SSH prompts)
for f in /etc/X11/xinit/xinitrc.d/?*.sh; do [ -x "$f" ] && . "$f"; done; unset f
# VirtualBox: screen auto-resize + shared clipboard
[ -x /usr/bin/VBoxClient-all ] && VBoxClient-all
exec i3
EOF

  write_once ~/.zprofile <<'EOF'
typeset -U path
path=(/usr/local/go/bin $HOME/go/bin $HOME/.cargo/bin $HOME/.local/bin $path)

# SSH agent from gcr (gnome-keyring): key passphrases can be saved in the keyring
export SSH_AUTH_SOCK=$XDG_RUNTIME_DIR/gcr/ssh

# Login on tty1 -> X + i3 (no display manager)
if [[ -z $DISPLAY && $XDG_VTNR == 1 ]]; then
  exec startx
fi
EOF

  # picom: its stock config without fading (~330 ms in and out: it delayed the
  # Mod+Tab switcher, rofi menus and workspace switches). Not no-fading-openclose:
  # it skips create/destroy only, and i3 hides/shows windows on workspace switch.
  # Shadows and opacity stay as shipped.
  sed 's/^fading = true;$/fading = false;/' /etc/xdg/picom.conf |
    write_once ~/.config/picom/picom.conf
  if ! grep -q '^fading = false;' ~/.config/picom/picom.conf; then
    warn "~/.config/picom/picom.conf: windows still fade in and out (fading)"
  fi
  # picom in VirtualBox (no real GPU) flickers and leaves black areas. Its
  # autostart entry is overridden there; on real hardware it runs.
  if is_vbox; then
    write_once ~/.config/autostart/picom.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=picom
Hidden=true
EOF
  fi

  # i3 isn't a desktop xdg-desktop-portal knows: use the GTK backend for
  # everything (file pickers, and the color-scheme that browsers read)
  write_once ~/.config/xdg-desktop-portal/portals.conf <<'EOF'
[preferred]
default=gtk
EOF

  # Dark theme + fonts. GTK3 on X11 (no xsettings daemon) reads settings.ini;
  # GTK4, the portal and the browsers read dconf. dconf is set only when
  # settings.ini is new, so later choices made in nwg-look survive re-runs.
  if [[ ! -e ~/.config/gtk-3.0/settings.ini ]]; then
    { gsettings set org.gnome.desktop.interface gtk-theme Adwaita-dark &&
      gsettings set org.gnome.desktop.interface color-scheme prefer-dark &&
      gsettings set org.gnome.desktop.interface font-name "$UI_FONT $UI_FONT_SIZE" &&
      gsettings set org.gnome.desktop.interface monospace-font-name "$MONO_FONT $MONO_FONT_SIZE"; } ||
      warn "Could not set the theme/fonts in dconf (no session bus?). Use nwg-look."
  fi
  write_once ~/.config/gtk-3.0/settings.ini <<EOF
[Settings]
gtk-theme-name=Adwaita-dark
gtk-application-prefer-dark-theme=1
gtk-font-name=$UI_FONT $UI_FONT_SIZE
EOF

  # Default families for every app (browsers included). Characters the first
  # font lacks fall through the list: Arabic, Hebrew, CJK and emoji come from Noto.
  write_once ~/.config/fontconfig/fonts.conf <<EOF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <alias>
    <family>sans-serif</family>
    <prefer>
      <family>$UI_FONT</family>
      <family>Noto Sans</family>
      <family>Noto Sans Arabic</family>
      <family>Noto Sans Hebrew</family>
      <family>Noto Sans CJK JP</family>
      <family>Noto Color Emoji</family>
    </prefer>
  </alias>
  <alias>
    <family>serif</family>
    <prefer>
      <family>Noto Serif</family>
      <family>Noto Naskh Arabic</family>
      <family>Noto Serif Hebrew</family>
      <family>Noto Serif CJK JP</family>
      <family>Noto Color Emoji</family>
    </prefer>
  </alias>
  <alias>
    <family>monospace</family>
    <prefer>
      <family>$MONO_FONT</family>
      <family>Noto Sans Mono</family>
      <family>Noto Sans Mono CJK JP</family>
      <family>Noto Color Emoji</family>
    </prefer>
  </alias>
</fontconfig>
EOF

  write_once ~/.config/alacritty/alacritty.toml <<EOF
[font]
normal = { family = "$MONO_FONT", style = "Regular" }
size = $MONO_FONT_SIZE
EOF
  write_once ~/.config/gtk-4.0/settings.ini <<'EOF'
[Settings]
gtk-interface-color-scheme=dark
EOF
  # GTK >= 4.20 ignores gtk-application-prefer-dark-theme (pavucontrol came up
  # light): carry a dark choice written that way over to the new key.
  if grep -q '^gtk-application-prefer-dark-theme=1' ~/.config/gtk-4.0/settings.ini &&
     ! grep -q '^gtk-interface-color-scheme=' ~/.config/gtk-4.0/settings.ini; then
    echo 'gtk-interface-color-scheme=dark' >>~/.config/gtk-4.0/settings.ini
  fi
  # Icons are added apart from the theme so systems set up before them get
  # them too. A gtk-icon-theme-name line (ours or nwg-look's) means an icon
  # theme was already chosen: leave it.
  if ! grep -q '^gtk-icon-theme-name=' ~/.config/gtk-3.0/settings.ini; then
    gsettings set org.gnome.desktop.interface icon-theme "$ICON_THEME" ||
      warn "Could not set the icon theme in dconf (no session bus?). Use nwg-look."
    local f
    for f in ~/.config/gtk-{3,4}.0/settings.ini; do
      grep -q '^gtk-icon-theme-name=' "$f" || echo "gtk-icon-theme-name=$ICON_THEME" >>"$f"
    done
  fi
  # Notifications (OSD, screenshots, wallpaper) in the UI font; dunst's own
  # default is "Monospace 8". Everything else keeps dunst's defaults.
  write_once ~/.config/dunst/dunstrc <<EOF
[global]
    font = $UI_FONT $UI_FONT_SIZE
EOF

  xdg-user-dirs-update   # ~/Documents, ~/Downloads... (keeps existing ones)
}

# A first wallpaper on the theme asked at the start (HF_WALLPAPER), downloaded
# by hflinux-desktop (wallhaven.cc). Mod+] / Mod+[ browse more later. Re-runs
# with the same theme keep the current one; "none" leaves the wallpaper alone.
step_wallpaper() {
  msg "Wallpaper"
  local state=~/.config/hflinux dir
  dir=$(xdg-user-dir PICTURES)/Wallpapers
  if [[ $HF_WALLPAPER == none ]]; then
    info "No theme, skipping. Later: Mod+Space, \"wallpaper theme\"."
    return
  fi
  if [[ $(cat "$state/wallpaper-theme" 2>/dev/null) == "$HF_WALLPAPER" ]] &&
     grep -qF "'$dir/" ~/.fehbg 2>/dev/null; then
    info "Theme '$HF_WALLPAPER' already set, keeping the current wallpaper."
    return
  fi
  mkdir -p "$state"
  printf '%s\n' "$HF_WALLPAPER" >"$state/wallpaper-theme"
  hflinux-desktop wallpaper new ||
    warn "No wallpaper downloaded (theme '$HF_WALLPAPER'). Try later with Mod+] or another theme."
}

# Keyring unlocked by the login password (tty login, no display manager), and
# an always-on SSH agent (gcr-ssh-agent): the first time a key in ~/.ssh is
# used it asks for its passphrase and can save it in the keyring, so later
# logins load it without asking.
# sshd: keys only (no passwords), no root login, and ufw lets SSH in with rate
# limiting (6 connections in 30 s per IP). Authorized keys: HF_SSH_KEY (a
# public key line) and any ~/.ssh/id_*.pub already copied here. With the same
# key on every machine, that lets the user's other machines in.
step_keyring() {
  msg "Keyring + SSH agent + sshd"
  pam_append /etc/pam.d/login  auth     'auth       optional     pam_gnome_keyring.so'
  pam_append /etc/pam.d/login  session  'session    optional     pam_gnome_keyring.so auto_start'
  pam_append /etc/pam.d/passwd password 'password   optional     pam_gnome_keyring.so'   # keep keyring password in sync
  systemctl --user enable --now "${USER_SERVICES[@]}"
  info "Keyring unlocks at login; SSH agent socket: \$XDG_RUNTIME_DIR/gcr/ssh"

  sudo_write_once /etc/ssh/sshd_config.d/10-hflinux.conf <<'EOF'
# hflinux: public keys only
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
EOF
  # Host keys are normally made by sshdgenkeys.service on sshd's first start,
  # so `sshd -t` on a fresh system fails with "no hostkeys available".
  # ssh-keygen -A only creates the missing ones.
  sudo ssh-keygen -A >/dev/null
  sudo sshd -t
  sudo systemctl enable --now sshd
  sudo ufw limit ssh >/dev/null

  local auth=~/.ssh/authorized_keys key keys=()
  [[ -z ${HF_SSH_KEY-} ]] || keys+=("$HF_SSH_KEY")
  for key in ~/.ssh/id_*.pub; do if [[ -f $key ]]; then keys+=("$(<"$key")"); fi; done
  mkdir -p ~/.ssh; chmod 700 ~/.ssh
  touch "$auth"; chmod 600 "$auth"
  for key in "${keys[@]}"; do
    if ! grep -qxF "$key" "$auth"; then echo "$key" >>"$auth"; info "Authorized SSH key: ${key##* }"; fi
  done
  if [[ -s $auth ]]; then
    info "sshd on (keys only, port 22, ufw rate-limited): $(grep -c . "$auth") key(s) in ~/.ssh/authorized_keys"
  else
    warn "sshd is keys-only but ~/.ssh/authorized_keys is empty: nobody can log in over SSH yet."
    warn "Copy your key to ~/.ssh and re-run setup.sh, or add its .pub line to ~/.ssh/authorized_keys."
  fi
}

# fwupd updates UEFI firmware through its own EFI binary. With our own Secure
# Boot keys (no shim) it must be signed by them: sbctl signs it now and again
# on every fwupd update (sbctl's pacman hook re-signs files in its database).
step_firmware() {
  msg "Firmware updates (fwupd)"
  if ! command -v sbctl >/dev/null || [[ ! -e $FWUPD_EFI ]]; then
    info "No sbctl Secure Boot setup, nothing to sign."
    return
  fi
  if [[ $(sudo sbctl list-files) == *"$FWUPD_EFI"* ]]; then
    info "fwupd EFI binary already signed."
  else
    sudo sbctl sign -s -o "$FWUPD_EFI.signed" "$FWUPD_EFI"
  fi
  local conf=/etc/fwupd/fwupd.conf
  # fwupd.conf is root-only (0640): grep it with sudo.
  if ! sudo grep -q '^DisableShimForSecureBoot' "$conf"; then
    if sudo grep -q '^\[uefi_capsule\]' "$conf"; then
      sudo sed -i '/^\[uefi_capsule\]/a DisableShimForSecureBoot=true' "$conf"
    else
      printf '\n[uefi_capsule]\nDisableShimForSecureBoot=true\n' | sudo tee -a "$conf" >/dev/null
    fi
  fi
  info "Check with: fwupdmgr get-devices / fwupdmgr refresh && fwupdmgr get-updates"
}

step_shell() {
  msg "zsh + oh-my-zsh"
  if [[ ! -d ~/.oh-my-zsh ]]; then
    sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
  else
    info "oh-my-zsh already installed."
  fi
  # Tool init lives in oh-my-zsh's custom dir, so ~/.zshrc stays stock
  write_once ~/.oh-my-zsh/custom/hflinux.zsh <<'EOF'
# nvm
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"
EOF
  if [[ $(getent passwd "$USER" | cut -d: -f7) != /usr/bin/zsh ]]; then
    sudo chsh -s /usr/bin/zsh "$USER"
    info "Default shell: zsh"
  fi
}

step_git() {
  msg "git"
  git config --global user.name "$HF_GIT_NAME"
  git config --global user.email "$HF_GIT_EMAIL"
  git config --global init.defaultBranch "$GIT_DEFAULT_BRANCH"
  info "$HF_GIT_NAME <$HF_GIT_EMAIL>, default branch $GIT_DEFAULT_BRANCH"
}

step_languages() {
  msg "Rust (rustup)"
  if rustup toolchain list 2>/dev/null | grep -q '^stable'; then rustup update stable; else rustup default stable; fi

  msg "Go (go.dev)"
  local arch latest current file sha tmp
  case $(uname -m) in x86_64) arch=amd64 ;; aarch64) arch=arm64 ;; *) die "Unsupported arch for Go"; esac
  latest=$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -n1)
  current=$(/usr/local/go/bin/go env GOVERSION 2>/dev/null || true)
  if [[ $current == "$latest" ]]; then
    info "$latest already installed."
  else
    file="$latest.linux-$arch.tar.gz"
    sha=$(curl -fsSL 'https://go.dev/dl/?mode=json' | jq -r --arg f "$file" '.[].files[] | select(.filename == $f) | .sha256')
    [[ -n $sha ]] || die "No checksum found for $file"
    tmp=$(mktemp -d)
    curl -fsSLo "$tmp/$file" "https://go.dev/dl/$file"
    echo "$sha  $tmp/$file" | sha256sum -c --quiet -
    sudo rm -rf /usr/local/go
    sudo tar -C /usr/local -xzf "$tmp/$file"
    rm -rf "$tmp"
    info "Installed $latest in /usr/local/go"
  fi

  msg "Python (uv)"
  uv python install   # latest CPython, managed by uv

  msg "Node (nvm)"
  if [[ ! -d ~/.nvm ]]; then git clone -q https://github.com/nvm-sh/nvm.git ~/.nvm; fi
  git -C ~/.nvm fetch -q --tags
  git -C ~/.nvm checkout -q "$(git -C ~/.nvm describe --abbrev=0 --tags --match 'v[0-9]*' "$(git -C ~/.nvm rev-list --tags --max-count=1)")"
  # nvm.sh doesn't survive `set -eu`: run it in a clean shell
  NVM_DIR=~/.nvm bash -c '. "$NVM_DIR/nvm.sh" && nvm install --lts && nvm alias default "lts/*"'
}

# Battery lifespan: stop charging at BATTERY_STOP %, resume below BATTERY_START %.
# ThinkPads keep the thresholds in the embedded controller; the udev rule sets
# them again whenever the battery appears, for machines that don't.
step_battery() {
  msg "Battery charge thresholds"
  local f start ends=(/sys/class/power_supply/BAT*/charge_control_end_threshold)
  if [[ ! -e ${ends[0]} ]]; then info "No battery with charge thresholds, skipping."; return; fi
  sudo_write_once /etc/udev/rules.d/90-battery-thresholds.rules <<EOF
# hflinux: battery charge thresholds (end first: start must stay below it)
ACTION=="add", SUBSYSTEM=="power_supply", KERNEL=="BAT[0-9]*", ATTR{charge_control_end_threshold}="$BATTERY_STOP"
ACTION=="add", SUBSYSTEM=="power_supply", KERNEL=="BAT[0-9]*", ATTR{charge_control_start_threshold}="$BATTERY_START"
EOF
  for f in "${ends[@]}"; do
    start=${f%end_threshold}start_threshold
    echo "$BATTERY_STOP" | sudo tee "$f" >/dev/null || warn "Could not set $f"
    if [[ -e $start ]]; then echo "$BATTERY_START" | sudo tee "$start" >/dev/null || warn "Could not set $start"; fi
    info "${f%/*}: charges between $(cat "$start" 2>/dev/null || echo ?)% and $(cat "$f")%"
  done
}

step_services() {
  msg "Services"
  local s=("${SERVICES[@]}")
  is_vbox && s+=(vboxservice)
  sudo systemctl enable --now "${s[@]}"
  local g
  for g in "${USER_GROUPS[@]}"; do
    if ! id -nG "$USER" | grep -qw "$g"; then
      sudo usermod -aG "$g" "$USER"
      info "Added $USER to group $g (applies at next login)"
    fi
  done
}

# --- Main ---------------------------------------------------------------------
[[ $EUID -ne 0 ]] || die "Run as your user, not root (sudo is used where needed)."

preflight
msg "Configuration"
ask HF_GIT_NAME  "Git user.name"  "$(git config --global user.name 2>/dev/null || true)"
ask HF_GIT_EMAIL "Git user.email" "$(git config --global user.email 2>/dev/null || true)" valid_email
ask HF_WALLPAPER "Wallpaper theme, e.g. mountains (none = no wallpaper)" \
  "$(cat ~/.config/hflinux/wallpaper-theme 2>/dev/null || echo none)"

# Passwordless sudo for this run only: makepkg and yay call sudo on their own,
# sometimes long after the last prompt, and a cached sudo timestamp doesn't
# reliably cover them. The drop-in sorts after 00_<user> (last match wins) and
# is removed on exit, including errors and Ctrl+C.
sudo -v
SUDO_DROPIN=/etc/sudoers.d/99-hflinux-setup
sudo install -m 0440 /dev/stdin "$SUDO_DROPIN" <<<"$USER ALL=(ALL) NOPASSWD: ALL"
trap 'sudo rm -f "$SUDO_DROPIN"' EXIT
trap 'exit 130' INT TERM
# The tools installed below (go, cargo, uv's python) are on PATH from the next
# login (~/.zprofile); put them there for this run too
export PATH=/usr/local/go/bin:$HOME/go/bin:$HOME/.cargo/bin:$HOME/.local/bin:$PATH
LOG=~/hflinux-setup.log
exec > >(tee -a "$LOG") 2>&1
echo "===== setup.sh $(date -Is) ====="

step_tpm
step_repos
step_mirrors
step_packages
step_aur
step_desktop
step_wallpaper
step_keyring
step_firmware
step_shell
step_git
step_languages
step_battery
step_services

msg "setup.sh finished (log: $LOG)"
next_steps
cat <<'EOF'
  Then:
    sudo tailscale up     # join your tailnet
    gh auth login         # GitHub CLI

EOF
