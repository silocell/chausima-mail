# Spire OS

**A free FlowOS alternative: Linux with a Windows-style desktop that runs apps from every system.** Made by Chausima Systems.

- **Base:** Ubuntu 24.04 LTS packages (stable, long support, huge software choice)
- **Desktop:** Cinnamon, set up like Windows: taskbar, Start menu, system tray, dark Arc theme, Papirus icons
- **Apps from every system open with a double-click** (`sk-os-open`):
  - Windows `.exe` `.msi` `.bat` - Wine (newest stable from WineHQ), Winetricks, Bottles
  - Android `.apk` - Waydroid (Android in a container; downloaded on first use)
  - Mac `.dmg` `.pkg` - opened as a folder to get the files out; Darling if it installs (experimental: few Mac apps run)
  - Linux `.deb` `.rpm` `.AppImage` `.flatpakref`, and Java `.jar`
- **Windows and Mac commands in the terminal:** `dir`, `cls`, `ipconfig`, `tasklist`, `taskkill`, `shutdown /r`,
  PowerShell's `Get-ChildItem` and `Get-FileHash`, and the Mac's `open`, `pbcopy`, `say`, `brew install`... all work.
  Type `sk-commands` for the list (`touch ~/.no-sk-commands` turns them off)
- **Games, like SteamOS:** Steam with Proton switched on for every game, Heroic (Epic, GOG, Amazon) and Lutris one click
  away, GameMode, MangoHud, 32-bit Vulkan drivers, SteamOS's memory settings, compressed memory (zram), the newer
  (HWE) kernel, and a one-click graphics-driver installer for NVIDIA
- **More apps:** Flatpak + Flathub in Software, plus everything in Ubuntu's archive (apt)
- **Included:** Firefox (from Mozilla, not a snap), LibreOffice Writer/Calc, VLC, GIMP, a terminal, file manager, disk tools
- **Installer:** Calamares (install alone or next to Windows)

A pure OS: no ads, no tracking, no accounts, nothing pushed at you. It's your computer: root access with `sudo`, tinker with anything.

## Get it

Releases have the ISO in parts (GitHub allows 2 GB per file). Download every part and join them:

- Windows (Command Prompt): `copy /b sk-os-...iso.part0+sk-os-...iso.part1 sk-os-....iso`
- Linux/Mac: `cat sk-os-...iso.part* > sk-os-....iso`

Write it to a USB stick (Rufus, balenaEtcher or Ventoy), boot from it, and try Spire OS without installing. The desktop has
**Install Spire OS** when you're ready. If it won't boot, turn off Secure Boot in the firmware settings.

**Needs:** a 64-bit PC, 4 GB RAM (8 GB for Android apps / Windows games), 25 GB of disk to install.

## Build it yourself

On Ubuntu 24.04 with ~25 GB free: `sudo ./build/build.sh` -> `out/spire-os-<version>-amd64.iso`.
GitHub Actions builds every change, boots it in a virtual machine (BIOS and UEFI) and keeps screenshots.

- `build/build.sh` - base system, squashfs, bootable ISO (GRUB, BIOS + UEFI)
- `build/chroot.sh` - packages, desktop, Wine/Steam/Waydroid/Flatpak, Spire OS name and look
- `build/files/` - settings copied into the system (theme defaults, login screen, launchers, installer, welcome)
- `branding/` - wallpaper, logo and boot splash (the Chausima Systems mark)

## Notes

Spire OS isn't made by or connected with Canonical, Ubuntu, Microsoft or Windows. It's built from Ubuntu's packages and
carries its own name and artwork. **All rights reserved**: Spire OS's own scripts, settings and artwork may not be copied, changed or redistributed without permission, but anyone may download and use Spire OS for free, personally or commercially (see [LICENSE](LICENSE)). The open-source programs inside Spire OS keep their own licences.
See [docs/KNOWN-ISSUES.md](docs/KNOWN-ISSUES.md).
