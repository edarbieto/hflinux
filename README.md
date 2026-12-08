# hflinux

Install and setup scripts for Arch Linux. Not a distro: plain Arch, installed and configured by two scripts.

| Script | Runs on | Does |
|---|---|---|
| `install.sh` | Arch live ISO | Partitions the disk and installs a minimal base system. Replaces archinstall. |
| `setup.sh` | the fresh install, as your user | Installs and configures everything else: TPM unlock, i3, apps, shell, toolchains. |

Each phase is one self-contained file, fetched with curl: nothing to clone, no framework installed on the machine.

## Quick start

1. Boot the [Arch ISO](https://archlinux.org/download/) in **UEFI** mode.
2. Connect to the internet. Wired works out of the box. For wifi: `iwctl --passphrase '<passphrase>' station wlan0 connect '<SSID>'` (`iwctl device list` shows the device name).
3. Run the installer:
   ```sh
   curl -fsSL https://raw.githubusercontent.com/edarbieto/hflinux/master/install.sh -o install.sh && bash install.sh
   ```
4. Answer the questions, confirm, and reboot into the new system.
5. Log in on the tty, connect to wifi if needed (`nmcli device wifi connect '<SSID>' --ask`), and run `setup.sh`.

## install.sh

### What it asks

| Question | Notes |
|---|---|
| Disk | Numbered list. The USB the ISO booted from is excluded. The whole disk is erased. |
| Hostname | |
| Username + password | The user is added to `wheel` and gets sudo. |
| LUKS (y/n) + passphrase | Encrypts the root partition. Default: yes. |
| Timezone | `Region/City` or `UTC`, typed in full, with Tab completion. |

It shows a summary and asks you to type `yes` before touching the disk.

### What is fixed

| Area | Choice |
|---|---|
| Partitions | GPT: 2 GiB ESP (FAT32, mounted at `/boot`) + ext4 root on the rest of the disk. Nothing else. |
| Encryption | LUKS2 on root, unlocked by systemd in the initramfs (`sd-encrypt`). The `keyboard` hook runs before `autodetect`, so any USB keyboard can type the passphrase. |
| Boot | systemd-boot + Unified Kernel Images (`arch-linux.efi` and a fallback), 3 s menu. |
| Kernel | `linux`, `linux-firmware`, and microcode matching the CPU. |
| Swap | zram with zstd (`zram-generator`); zswap disabled. |
| Locale | `en_US.UTF-8`, `us` keymap. |
| Network | NetworkManager with the iwd wifi backend (NetworkManager handles wired). |
| Audio | PipeWire (pulse, alsa and jack shims) + WirePlumber. |
| Services | bluetooth, cups, ufw (enabled: deny incoming), timesyncd, fstrim.timer, systemd-boot-update. |
| Fonts | noto (+ cjk and emoji), liberation, dejavu. |
| Accounts | root is locked. Use sudo. |
| pacman | `Color`, `ParallelDownloads = 5`. |

To change any of these, edit the variables at the top of `install.sh` (`LOCALE`, `KEYMAP`, `ESP_SIZE`, `PACKAGES`, `SERVICES`, ...).

### Unattended runs

Every question can be answered through an environment variable, which is handy for testing:

```sh
HF_DISK=/dev/sda HF_HOSTNAME=test HF_USER=me HF_PASSWORD=test \
HF_LUKS=n HF_TIMEZONE=UTC HF_YES=1 HF_REBOOT=n bash install.sh
```

The log is saved to `/var/log/hflinux-install.log` on the new system.

### After the first boot

- Wifi: `nmcli device wifi connect <SSID> --ask` or `nmtui`.
- Open ports when needed, e.g. `sudo ufw allow 8080/tcp` (`setup.sh` already lets SSH in).

## setup.sh

Run it as your user (not root) on the new system:

```sh
curl -fsSL https://raw.githubusercontent.com/edarbieto/hflinux/master/setup.sh -o setup.sh && bash setup.sh
```

It asks only for git `user.name` and `user.email` and a wallpaper theme (e.g. `mountains`, or `none`) at the start, then runs unattended (`HF_GIT_NAME`, `HF_GIT_EMAIL`, `HF_WALLPAPER` answer them too). It is safe to re-run, never overwrites an existing config file, and logs to `~/hflinux-setup.log`. To get a newer version's config files anyway, run it as `HF_OVERWRITE=1 bash setup.sh`: each rewritten file's previous copy is kept as `<file>.hflinux-bak`.

| Step | What it does |
|---|---|
| TPM2 | Auto-unlock of the LUKS root (see [Secure Boot and TPM](#secure-boot-and-tpm)). |
| Mirrors | Installs `reflector` and ranks mirrors before the big download: the 10 fastest of the 20 most recently synced HTTPS mirrors, worldwide. `reflector.timer` re-ranks them weekly. |
| pacman | Full upgrade + every package in `PACMAN_PACKAGES`. Adds VirtualBox guest utils when running in VirtualBox. |
| GPU | Drivers picked by PCI vendor. Intel: `vulkan-intel` + `intel-media-driver`. AMD: `vulkan-radeon`. NVIDIA: `nvidia-open` + `nvidia-utils`. Hybrid laptops get both. VMs: `vulkan-swrast`. |
| AUR | Builds `yay-git`, then installs google-chrome, visual-studio-code-bin and anydesk-bin. |
| Desktop | i3's stock config, changed only where needed: new workspaces open in tabbed layout; the mod key is Super (`I3_MOD`), which sits on the left Alt key (see Keyboard below); `Mod+L` locks the screen (stock: focus up, still on `Mod+↑`); `Mod+Space` opens the launcher (see [Keys](#keys)); `Mod+Shift+1..0` moves the window to a workspace and goes there with it (stock: you stay behind); the wallpaper set with azote (`~/.fehbg`) is restored on login (through `~/.config/autorandr/postswitch`, see displays below). Default apps in `~/.config/mimeapps.list`: Chrome for web links and HTML, Sublime Text for text and code, Thunar for folders. The bar is at the top, with one Nerd Font icon per indicator instead of a label (`~/.config/i3status/config`): Wi-Fi, Ethernet, battery (the icon shows discharging, charging or plugged in), free disk, CPU usage, used memory, volume (a muted speaker when muted), screen brightness, and the clock with weekday and AM/PM, e.g. `Thu 2026-01-01 3:00 PM`. The tray sits on the primary output (the laptop screen), not on an external monitor. `~/.zprofile` runs `startx` on tty1 login. No display manager. Tray apps start through the stock config's `dex --autostart`. i3 also starts the polkit agent. `~/.xinitrc` passes `DISPLAY` to systemd user services (dunst, keyring prompts). `xdg-user-dirs-update` creates `~/Documents`, `~/Downloads`, etc. |
| Wallpaper | Downloads one on the theme you gave from [wallhaven.cc](https://wallhaven.cc) (public API, no key): safe-for-work, "general" category, 4K (3840×2160), or at least 1920×1080 in 16:9 when the theme has no 4K ones. Saved in `~/Pictures/Wallpapers` and set through `~/.fehbg`. `Mod+]` / `Mod+[` browse them (next after the newest downloads a new one), `Mod+Shift+W` shows the current one in Thunar, and the launcher's "Wallpaper theme" changes the theme. The theme and the download order are kept in `~/.config/hflinux/`. Re-running with the same theme keeps the current wallpaper; `none` leaves it alone. |
| Keyring + SSH | `pam_gnome_keyring` in `/etc/pam.d/login` unlocks the login keyring with your login password (and `/etc/pam.d/passwd` keeps it in sync). `gcr-ssh-agent.socket` is the SSH agent (`SSH_AUTH_SOCK=$XDG_RUNTIME_DIR/gcr/ssh`, set in `~/.zprofile`). The first time a key in `~/.ssh` is used, it asks for the passphrase and offers to save it in the keyring, so later logins don't ask. Manage it all with `seahorse`. `sshd` is on, **public keys only** (no passwords, no root login: `/etc/ssh/sshd_config.d/10-hflinux.conf`), and ufw lets SSH in with rate limiting (`ufw limit ssh`). Authorized keys: any `~/.ssh/id_*.pub` copied there before running `setup.sh`, plus `HF_SSH_KEY` (a public key line). Without one, nobody can log in over SSH until you add it to `~/.ssh/authorized_keys`. |
| Firmware | `fwupd`. With sbctl's Secure Boot keys, its EFI binary is signed (and re-signed on updates) and `DisableShimForSecureBoot=true` is set. Use `fwupdmgr refresh && fwupdmgr get-updates`, then `fwupdmgr update` (on AC power). A BIOS or UEFI dbx update usually means re-enrolling the TPM: see [Secure Boot and TPM](#secure-boot-and-tpm). |
| Shell | zsh as the default shell, oh-my-zsh as it ships. Tool init goes in `~/.oh-my-zsh/custom/hflinux.zsh`. |
| git | `user.name`, `user.email`, `init.defaultBranch master`. |
| Rust | `rustup` with the stable toolchain. |
| Go | Latest release from go.dev into `/usr/local/go`, checksum verified. Re-running updates it. |
| Python | `uv` (pacman) + the latest CPython via `uv python install`. |
| Node | `nvm` (latest release, in `~/.nvm`) + the current LTS as default. |
| Battery | Where the kernel exposes charge thresholds (ThinkPads and others): charging stops at 80 % and resumes below 75 % (`BATTERY_STOP` / `BATTERY_START`), set now and again by a udev rule. Skipped on machines without them. |
| Services | `tailscaled`, `autorandr` (re-detects monitors after resume), `power-profiles-daemon`, `docker.socket` (dockerd starts on first use), `paccache.timer` (keeps the last 3 versions of each package in the cache), `reflector.timer` (+ `vboxservice` in VirtualBox). User units: `gnome-keyring-daemon.socket`, `gcr-ssh-agent.socket`. Your user joins the `docker` group (applies at next login). |

Packages:
- **CLI:** base-devel, git, github-cli, openssh, tmux, htop, fastfetch, ripgrep, jq, zsh, vi, vim, neovim.
- **Archives:** 7zip, unrar, unzip, zip.
- **Desktop:** Xorg, i3 (wm, status), xsecurelock + xss-lock, dmenu, dex, alacritty.
  - Keyboard in X: US international with AltGr dead keys (`us` / `altgr-intl`): `AltGr+'` then `e` gives `é`, `AltGr+n` gives `ñ`, and plain `'` and `"` type normally. Set in `/etc/X11/xorg.conf.d/00-keyboard.conf` (`X11_LAYOUT` / `X11_VARIANT` / `X11_OPTIONS` in `setup.sh`). The console (tty) keeps plain `us`.
  - Left Alt and left Win are swapped (`altwin:swap_lalt_lwin`): the key next to the space bar (where Cmd is on a Mac) is Super, i3's mod key, and apps never see it, so i3 doesn't steal any app shortcut (browser `Alt+1…9`, `Alt+←/→`, editor `Alt+↑/↓`, zsh `Alt+F`...). Alt for apps is on the left Win key. The right Alt stays AltGr.
  - Touchpad: tap-to-click and natural scrolling on (`/etc/X11/xorg.conf.d/30-touchpad.conf`). Mice are unchanged.
  - Launcher: `rofi`, a small centered box with a 1px border and a line under the input, in the monospace font (input line + up to 8 results, no icons, no prompt label), fuzzy matching (`~/.config/rofi/config.rasi`). The power menu is the same box, narrower and without the input line.
- **Desktop settings (GUI):**
  - wifi/network: `nm-applet` tray icon + `nm-connection-editor`;
  - bluetooth: `blueman` tray icon + `blueman-manager`;
  - sound: `pavucontrol` + `pasystray` tray icon;
  - displays/resolution: autorandr applies a layout at login, when a monitor is plugged in or out, and after resume, then redraws the wallpaper (`~/.config/autorandr/postswitch`, also run by i3 at login). The same script sets the color depth: the driver's default (the deepest color the screen claims), except for screens listed in its `FORCE_8BPC`, which get 8 bits per color (see [Troubleshooting](#troubleshooting)). With no saved profile it falls back to `horizontal`: every connected screen on, side by side, at its largest mode (`~/.config/autorandr/default` → `horizontal`). To keep a specific layout for a monitor combination, set it with `arandr`, then run `autorandr --save <name>` (e.g. `laptop`, `docked`);
  - wallpaper: `azote` (sets it with `feh`);
  - files: `thunar` (+ `gvfs` for trash and USB mounts, `tumbler` for thumbnails, `xarchiver` + `thunar-archive-plugin` for archives from the right-click menu);
  - lock screen: `Mod+L` → `loginctl lock-session` → `xss-lock` runs `xsecurelock`: black screen with a plain text password prompt (also on suspend);
  - password prompts for GUI apps: `polkit-gnome`; notifications: `dunst`; keyring GUI: `seahorse`.
- **Fonts:** noto-fonts (Latin, Cyrillic, Greek, Arabic, Hebrew, Indic and many other scripts), noto-fonts-cjk (Chinese, Japanese, Korean), noto-fonts-emoji, ttf-dejavu, ttf-liberation (metric-compatible with Arial/Times/Courier).
  - UI font: Source Sans 3 at 10.5 pt (14 px) for notifications (`~/.config/dunst/dunstrc`), the lock screen prompt, GTK and the default `sans-serif`. Monospace: Iosevka Nerd Font 11 for alacritty, `monospace`, i3 (tabs and bar, whose icons come from it) and rofi (launcher, window switcher, shortcut list). Both are variables at the top of `setup.sh`.
  - `~/.config/fontconfig/fonts.conf` puts them first and falls back to Noto for Arabic, Hebrew, CJK and emoji.
- **Tools:** maim + xclip (screenshots, clipboard), evince (PDF), brightnessctl, power-profiles-daemon, fwupd, docker + compose + buildx.
- **Desktop extras:** picom (compositor, no tearing; starts via its xdg autostart, except in VirtualBox where it flickers; its stock config in `~/.config/picom/picom.conf` with fading off, so menus and workspace switches appear at once; shadows and opacity as shipped), playerctl (media keys), brightnessctl (brightness keys), udiskie (USB automount + tray icon), nwg-look (GTK theme, icons, cursor, font and dark mode).
  - Dark by default: Adwaita-dark + "prefer dark" (dconf and `~/.config/gtk-{3,4}.0/settings.ini`, written only on the first run; GTK 4.20+ reads `gtk-interface-color-scheme=dark`, added on re-runs where the GTK4 file still has only the old `gtk-application-prefer-dark-theme=1`). To change it, in nwg-look pick a dark theme (e.g. Adwaita-dark) and set the color scheme to "prefer dark". It is stored in dconf, and the GTK portal (`~/.config/xdg-desktop-portal/portals.conf`) passes it to Chrome/Firefox, so sites using `prefers-color-scheme` switch to dark. In Chrome, leave Settings → Appearance → Mode on "Device".
  - Icons: Papirus-Dark (`ICON_THEME` in `setup.sh`), set in dconf and both `settings.ini` files unless they already name an icon theme, so it also reaches systems set up before it. Change it in nwg-look. Qt apps keep their own icons.
- **Apps:** firefox, google-chrome, VS Code, zed, tailscale, remmina + freerdp (RDP), vlc (all plugins), keepassxc, discord, telegram, dbeaver, anydesk, sublime-text (from Sublime HQ's pacman repo, added with its signing key).

After it finishes:
- `sudo tailscale up` to join your tailnet.
- `gh auth login` for GitHub.

## Keys

`Mod` is the left Alt key (it sends Super, see Keyboard above). i3's stock bindings, plus:

| Key | Action |
|---|---|
| `Mod+Space` | Launcher (rofi): type part of an app's name, Enter. It also lists Lock screen, Suspend, Log out, Reboot, Power off, Keyboard shortcuts, Save monitor layout, Next / Previous wallpaper, Wallpaper theme and Show wallpaper in folder (e.g. type `susp`). `Ctrl+Tab` switches to commands / open windows. `Enter` with no match does nothing. |
| `Mod+D` | Focus tiling ↔ floating (stock `Mod+Space`). |
| `Mod+Tab` | Window switcher, like Alt+Tab on Windows: the windows of every workspace and monitor except the focused one, most recently used first, the first one selected. Hold `Mod`: type to filter (words anywhere in workspace, program or title; `Backspace` erases), `Tab` moves down, `Shift` up; release `Mod` to go there (nothing happens if nothing matches), `Esc` cancels. A quick `Mod+Tab` toggles between the last two windows. Scratchpad windows aren't listed. |
| ``Mod+` `` | The same, only the windows of the focused program (same window class), like ``Cmd+` `` on a Mac. |
| `Mod+Shift+1..0` | Move the window to that workspace and go there with it (stock: only moves it). |
| `Mod+Ctrl+Arrows` | Move the current workspace to the monitor in that direction. |
| `Mod+L` | Lock the screen. |
| `Mod+Shift+E` | Power menu: lock, suspend, log out, reboot, power off (stock: "exit i3?" bar). |
| `Print` | Screenshot of a region → clipboard. |
| `Shift+Print` | Screenshot of a region → `~/Pictures/Screenshots`. |
| `Ctrl+Print` | Whole screen → `~/Pictures/Screenshots`. |
| `Mod+Shift+/` | This list of shortcuts, in a rofi box (type to filter, Esc closes). |
| `Mod+Shift+M` | Remember the current monitor layout: set it with `arandr` first. It's saved as an autorandr profile named after the connected monitors and applied automatically whenever they're connected again. |
| `Mod+]` / `Mod+[` | Next / previous wallpaper. Next after the newest downloads a new one on the theme. |
| `Mod+Shift+W` | Show the current wallpaper in its folder (Thunar, file selected). |
| Volume / brightness keys | Change in 5 % steps, show an OSD bar (dunst) and update `Vo:` / `Br:` in the bar. |
| Media keys | Play/pause, next, previous (`playerctl`). |

All of these call one helper, `/usr/local/bin/hflinux-desktop` (bar status line, OSD, screenshots, layout saving, power menu, shortcut list, wallpapers). `setup.sh` reinstalls it on every run.

## Secure Boot and TPM

`install.sh` sets up Secure Boot with [sbctl](https://github.com/Foxboron/sbctl) when the firmware is in **Setup Mode** (no Platform Key enrolled):

1. **BIOS, before installing:** enable Secure Boot and clear the keys ("Reset to Setup Mode" / "Delete all keys"). The unsigned Arch ISO still boots, because Secure Boot isn't enforced in Setup Mode. To check from the ISO: `bootctl status` should show `Secure Boot: disabled (setup)`.
2. **install.sh** detects Setup Mode and:
   - creates your own keys and enrolls them together with Microsoft's (`sbctl enroll-keys --microsoft`), which GPU/NIC option ROMs need on real hardware;
   - signs systemd-boot (as `systemd-bootx64.efi.signed`, so `bootctl` and `systemd-boot-update` always install a signed copy) and both UKIs;
   - keeps everything signed on future updates through sbctl's pacman and mkinitcpio hooks.

   Before asking anything, `install.sh` shows a firmware check: Secure Boot in Setup Mode and TPM 2.0 present. If either is missing, it says what to change in the BIOS and asks whether to continue, reboot straight into the firmware setup (`systemctl reboot --firmware-setup`) or quit. So you find out before typing anything or touching the disk. If you continue without Setup Mode, the summary says `skipped`.
3. **First boot:** enrolling the keys takes the firmware out of Setup Mode, so Secure Boot is enforced right away. Some firmware won't allow enabling Secure Boot while the keys are cleared; on those, enable it in the BIOS now (second BIOS visit).

Check it with `sbctl status` and `sbctl verify`. The plain `/boot/vmlinuz-linux` that the kernel package puts on the ESP is signed too, though only the UKIs are booted.

**TPM2 auto-unlock** (first step of `setup.sh`). If the root is LUKS, a TPM2 is present and Secure Boot is active, `setup.sh`:
- enrolls the TPM bound to PCR 7, the Secure Boot state (`systemd-cryptenroll --tpm2-pcrs=7`). It asks for the passphrase once;
- adds `rd.luks.options=tpm2-device=auto` to the kernel cmdline;
- rebuilds the UKIs, which sbctl re-signs.

From then on the disk unlocks by itself. If Secure Boot is disabled or its keys change, the TPM refuses (`TPM policy does not match current system state`) and the passphrase is asked instead. Turning Secure Boot back on restores auto-unlock with no re-enrollment.

**After a firmware update** (BIOS, or the UEFI dbx through `fwupdmgr update`), PCR 7 usually changes and the passphrase is asked again. Log in with it and re-enroll:

```sh
sudo systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7 /dev/<luks-partition>   # e.g. /dev/nvme0n1p2
```

The enrollment has to happen after Secure Boot is on, because PCR 7 changes when Secure Boot becomes active. If Secure Boot is off, `setup.sh` skips this step and says so.

`setup.sh` starts with a status check (LUKS, Secure Boot, TPM). If the root is LUKS and there's a TPM but Secure Boot is off, it offers to reboot straight into the firmware setup before doing anything, so you don't have to re-run it later. At the end it says whether a reboot is needed (kernel updated, TPM just enrolled) or logging in again is enough.

## Troubleshooting

- **Keyboard dead at the LUKS prompt after a firmware update.** Seen on a ThinkPad after an embedded controller (EC) update: the internal keyboard works in the BIOS and after boot, but the initramfs logs `atkbd serio0: Failed to enable keyboard on isa0060/serio0`. A USB keyboard works at the prompt. What fixed it: enter the BIOS setup, wait about 20 s, exit without saving, and reboot once more.
- **An installed Chrome web app doesn't show up in the launcher.** Chrome sometimes writes its `.desktop` file with `NoDisplay=true`. In `chrome://apps`, right-click the app → "Create shortcuts…" → tick "Applications menu".
- **External monitor stays black but `xrandr` shows it on.** Check the monitor's input source: monitors with several inputs can keep showing another one. If it's right, try 8 bits per color: `xrandr --output HDMI-1 --set 'max bpc' 8` (it applies at once; `12` goes back). Some screens claim deep color in their EDID but go black with it (an old Samsung TV at 1080p, on every cable and distro tried; a MacBook drives it fine). If 8 works, add the screen to `FORCE_8BPC` in `~/.config/autorandr/postswitch` so it's set on every login and hotplug; the script's comment shows how to get its ID. Don't cap every screen at 8: some HDMI 2.0 monitors go black at 8 and only work at the driver's default.
- **Expected messages in the logs:** mkinitcpio's `Possibly missing firmware for module` (drivers for hardware the machine doesn't have, mostly in the fallback image), pacman's `directory permissions differ on /boot/` (the ESP is mounted `0700` on purpose), and makepkg's `Skipping verification of source file PGP signatures` while yay downloads AUR sources (it verifies them in the build pass).

## Testing in VirtualBox

Both scripts were tested in VirtualBox 7.2 and on a ThinkPad (Intel graphics, wifi).

- The VM needs EFI, a TPM 2.0 and NAT networking.
- **Setup Mode:** with the VM powered off, `VBoxManage modifynvram <vm> inituefivarstore`. This wipes the keys.
- **Secure Boot on/off** (the "BIOS visit"): `VBoxManage modifynvram <vm> secureboot --enable|--disable`. Enabling it in the GUI enrolls VirtualBox's default keys instead, so the VM leaves Setup Mode.
- **NVRAM and snapshots:** the EFI variables and the vTPM state live in the VM's `.nvram` file. On VirtualBox 7.2, taking or restoring a snapshot can replace it with an empty or older copy: no keys, a fresh TPM, and LUKS asks for the passphrase. After a snapshot take/restore, compare the `.nvram` with the snapshot's `Snapshots/*.nvram` (or a backup you made) and copy the right one back with the VM powered off.
- picom flickers in VirtualBox (no real GPU), so `setup.sh` disables its autostart there.

## License

[MIT](LICENSE)
