#!/usr/bin/env bash
# Runs INSIDE the new system (chroot) during build.sh: packages, desktop, Windows/Android app support, branding.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 HOME=/root
VERSION="${SKOS_VERSION:-1.0-preview}"
MIRROR="${SKOS_MIRROR:-http://archive.ubuntu.com/ubuntu}"
say() { echo; echo "----- $* -----"; }
APT="apt-get -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"
req() { $APT install --no-install-recommends "$@"; }
# optional packages: each tried on its own, so one missing package doesn't stop the build
opt() { for p in "$@"; do $APT install --no-install-recommends "$p" >/dev/null 2>&1 && echo "  + $p" || echo "  - $p (not available, skipped)"; done; }

say "package sources"
echo "sk-os" > /etc/hostname
cat > /etc/apt/sources.list.d/ubuntu.sources <<EOF
Types: deb
URIs: $MIRROR
Suites: noble noble-updates noble-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: http://security.ubuntu.com/ubuntu
Suites: noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
rm -f /etc/apt/sources.list
dpkg --add-architecture i386
# no services start while building
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d; chmod +x /usr/sbin/policy-rc.d
apt-get update -q
req ca-certificates gnupg wget curl apt-transport-https software-properties-common

say "base system, kernel, live boot"
req systemd-sysv dbus sudo locales tzdata console-setup keyboard-configuration kbd \
  linux-generic casper discover laptop-detect os-prober network-manager wpasupplicant \
  plymouth plymouth-theme-spinner plymouth-label grub-pc-bin grub-efi-amd64-bin grub-efi-amd64-signed shim-signed grub2-common efibootmgr \
  bash-completion nano less htop zip unzip p7zip-full xz-utils rsync git build-essential python3 python3-pip pciutils usbutils
locale-gen en_GB.UTF-8 en_US.UTF-8 >/dev/null
update-locale LANG=en_GB.UTF-8

say "desktop: Cinnamon, laid out like Windows"
req xorg xserver-xorg-video-all xserver-xorg-input-all libgl1-mesa-dri mesa-vulkan-drivers \
  cinnamon-core lightdm slick-greeter \
  nemo gnome-terminal gnome-system-monitor gnome-calculator gnome-disk-utility file-roller eog evince \
  network-manager-gnome blueman pipewire pipewire-pulse wireplumber pavucontrol \
  fonts-noto-core fonts-noto-color-emoji fonts-dejavu-core fonts-liberation2 \
  xdg-user-dirs xdg-utils zenity policykit-1 gvfs-backends udisks2 cups system-config-printer
opt xdg-desktop-portal-gtk gnome-keyring libpam-gnome-keyring ntfs-3g exfatprogs alsa-utils pipewire-alsa \
  cinnamon-screensaver gnome-terminal-data
opt arc-theme papirus-icon-theme dmz-cursor-theme xed gparted synaptic gnome-screenshot neofetch fastfetch timeshift \
  libreoffice-writer libreoffice-calc libreoffice-gtk3 vlc gimp

say "SK Design (Chausima Design's apps in their own window)"
opt python3-gi gir1.2-gtk-3.0 gir1.2-webkit2-4.1

say "Firefox (from Mozilla, not a snap)"
install -d -m 0755 /etc/apt/keyrings
if wget -q https://packages.mozilla.org/apt/repo-signing-key.gpg -O /etc/apt/keyrings/packages.mozilla.org.asc; then
  echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" > /etc/apt/sources.list.d/mozilla.list
  printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n\nPackage: firefox*\nPin: release o=Ubuntu\nPin-Priority: -1\n' > /etc/apt/preferences.d/mozilla
  apt-get update -q && $APT install --no-install-recommends firefox && echo "  + firefox" || echo "  - firefox didn't install (skipped)"
else
  echo "  - Mozilla's server not reachable: Firefox skipped (Ubuntu's own firefox is only a snap)"
  rm -f /etc/apt/keyrings/packages.mozilla.org.asc
fi

say "Windows programs (.exe/.msi): Wine from WineHQ (newest stable), Winetricks; games: Steam with Proton"
# 32-bit graphics drivers too: most Windows games and Steam need them
req libgl1-mesa-dri:i386 mesa-vulkan-drivers:i386 libvulkan1 libvulkan1:i386 vulkan-tools
if wget -q https://dl.winehq.org/wine-builds/winehq.key -O /etc/apt/keyrings/winehq-archive.key \
   && wget -q https://dl.winehq.org/wine-builds/ubuntu/dists/noble/winehq-noble.sources -O /etc/apt/sources.list.d/winehq-noble.sources \
   && apt-get update -q && $APT install --install-recommends winehq-stable; then echo "  + WineHQ stable"
else
  echo "  - WineHQ not reachable: using Ubuntu's Wine"; rm -f /etc/apt/sources.list.d/winehq-noble.sources; apt-get update -q
  req wine wine64 wine32:i386
fi
req winetricks cabextract
opt fonts-wine
# Steam's licence question, answered here so the build doesn't stop (Steam shows its own agreement when first opened)
echo "steam steam/question select I AGREE" | debconf-set-selections
echo "steam steam/license note ''" | debconf-set-selections
opt steam-installer

say "smooth running and games: GameMode, MangoHud, zram (compressed memory), SteamOS-style settings, newer kernel, drivers"
opt gamemode mangohud systemd-zram-generator linux-generic-hwe-24.04 ubuntu-drivers-common power-profiles-daemon irqbalance
printf '[zram0]\nzram-size = ram / 2\ncompression-algorithm = zstd\nswap-priority = 100\n' > /etc/systemd/zram-generator.conf
# what SteamOS sets for games (some need lots of memory maps), and swapping to fast compressed memory first
printf 'vm.max_map_count = 2147483642\nvm.swappiness = 150\nvm.page-cluster = 0\nkernel.split_lock_mitigate = 0\n' > /etc/sysctl.d/90-sk-os-games.conf

say "every popular app file opens with a double-click"
# .deb (gdebi), .rpm (alien), .AppImage (FUSE), .jar (Java), .apk (Waydroid), .dmg (opened / Darling), .flatpakref (Software)
opt gdebi alien rpm libfuse2t64 default-jre p7zip-full dmg2img hfsprogs
# Darling (Mac programs, experimental): only if its newest release installs on this Ubuntu
DARLING=$(wget -qO- https://api.github.com/repos/darlinghq/darling/releases/latest | grep -o 'https://[^"]*amd64\.deb' | head -1 || true)
if [ -n "$DARLING" ] && wget -q "$DARLING" -O /tmp/darling.deb && $APT install /tmp/darling.deb >/dev/null 2>&1; then echo "  + darling (Mac programs, experimental)"
else echo "  - darling not installed (no release for this Ubuntu): .dmg files open as folders"; fi
rm -f /tmp/darling.deb

say "Android apps: Waydroid; more apps: Flatpak + Flathub"
req flatpak
opt gnome-software gnome-software-plugin-flatpak
flatpak remote-add --if-not-exists --system flathub https://dl.flathub.org/repo/flathub.flatpakrepo || true
if wget -q https://repo.waydro.id/waydroid.gpg -O /usr/share/keyrings/waydroid.gpg; then
  echo "deb [signed-by=/usr/share/keyrings/waydroid.gpg] https://repo.waydro.id/ noble main" > /etc/apt/sources.list.d/waydroid.list
  apt-get update -q && opt waydroid
else echo "  - waydroid repository not reachable (skipped)"; fi

say "virtual machines: Virtual Machine Manager (QEMU/KVM); WinBoat (Windows apps from a real Windows, in their own windows)"
opt qemu-system-x86 qemu-utils ovmf swtpm swtpm-tools virt-manager gnome-boxes libvirt-daemon-system docker.io docker-compose-v2 freerdp3-x11 linux-headers-generic-hwe-24.04
WINBOAT=$(wget -qO- https://api.github.com/repos/TibixDev/winboat/releases/latest | grep -o 'https://[^"]*amd64\.deb' | head -1 || true)
if [ -n "$WINBOAT" ] && wget -q "$WINBOAT" -O /tmp/winboat.deb && $APT install /tmp/winboat.deb >/dev/null 2>&1; then echo "  + winboat"
else echo "  - winboat not installed (no release found): the Full Windows helper installs it when asked"; fi
rm -f /tmp/winboat.deb
# new users can use Docker and virtual machines straight away
sed -i 's/^#\?EXTRA_GROUPS=.*/EXTRA_GROUPS="docker kvm libvirt"/; s/^#\?ADD_EXTRA_GROUPS=.*/ADD_EXTRA_GROUPS=1/' /etc/adduser.conf 2>/dev/null || true

say "the best of Arch too: Arch inside Spire OS (Distrobox + Podman, with yay and the AUR); Pacstall (AUR-style installs for Ubuntu)"
opt distrobox podman uidmap
PACSTALL=$(wget -qO- https://api.github.com/repos/pacstall/pacstall/releases/latest | grep -o 'https://[^"]*\.deb' | head -1 || true)
if [ -n "$PACSTALL" ] && wget -q "$PACSTALL" -O /tmp/pacstall.deb && $APT install /tmp/pacstall.deb >/dev/null 2>&1; then echo "  + pacstall"
else echo "  - pacstall not installed (no release found)"; fi
rm -f /tmp/pacstall.deb

say "installer (Calamares)"
opt calamares

say "Spire OS name everywhere (os-release, lsb-release, boot menu)"
VER_ID="${VERSION%%-*}"
dpkg-divert --local --rename --add /usr/lib/os-release >/dev/null
cat > /usr/lib/os-release <<EOF
PRETTY_NAME="Spire OS $VERSION"
NAME="Spire OS"
VERSION_ID="$VER_ID"
VERSION="$VERSION (Summit)"
VERSION_CODENAME=noble
ID=spire
ID_LIKE="ubuntu debian"
HOME_URL="https://github.com/silocell/sk-os"
SUPPORT_URL="https://github.com/silocell/sk-os/issues"
BUG_REPORT_URL="https://github.com/silocell/sk-os/issues"
LOGO=sk-os
UBUNTU_CODENAME=noble
EOF
ln -sf ../usr/lib/os-release /etc/os-release
dpkg-divert --local --rename --add /etc/lsb-release >/dev/null
# DISTRIB_ID stays Ubuntu: add-apt-repository, Software & Updates and many app installers stop working otherwise
printf 'DISTRIB_ID=Ubuntu\nDISTRIB_RELEASE=%s\nDISTRIB_CODENAME=noble\nDISTRIB_DESCRIPTION="Spire OS %s"\n' "24.04" "$VERSION" > /etc/lsb-release
printf 'Spire OS %s \\n \\l\n\n' "$VERSION" > /etc/issue
printf 'Spire OS %s\n' "$VERSION" > /etc/issue.net
sed -i 's/^GRUB_DISTRIBUTOR=.*/GRUB_DISTRIBUTOR="Spire OS"/' /etc/default/grub 2>/dev/null || echo 'GRUB_DISTRIBUTOR="Spire OS"' >> /etc/default/grub
# boot splash: the Spire OS start-up animation (its own theme; the spinner stays as a backup)
cp /usr/share/sk-os/splash.png /usr/share/plymouth/themes/spinner/watermark.png
update-alternatives --install /usr/share/plymouth/themes/default.plymouth default.plymouth /usr/share/plymouth/themes/spinner/spinner.plymouth 100 >/dev/null
update-alternatives --install /usr/share/plymouth/themes/default.plymouth default.plymouth /usr/share/plymouth/themes/spire/spire.plymouth 200 >/dev/null
update-alternatives --set default.plymouth /usr/share/plymouth/themes/spire/spire.plymouth >/dev/null

say "running inside VMware, VirtualBox-like VMs or QEMU: screen size, copy-paste, mouse (each only starts in its own VM)"
opt open-vm-tools open-vm-tools-desktop spice-vdagent qemu-guest-agent

say "Windows and Mac commands in the terminal (sk-commands)"
opt xclip tree traceroute espeak-ng
grep -q sk-os/commands.sh /etc/bash.bashrc || printf '\n# Spire OS: Windows and Mac commands (type sk-commands)\n[ -r /usr/share/sk-os/commands.sh ] && . /usr/share/sk-os/commands.sh\n' >> /etc/bash.bashrc

say "defaults (theme, wallpaper, apps) and the live user"
glib-compile-schemas /usr/share/glib-2.0/schemas
chmod +x /usr/bin/sk-os-* 2>/dev/null || true
# the live session's user and computer name
sed -i 's/^export USERNAME=.*/export USERNAME="skcode"/; s/^export USERFULLNAME=.*/export USERFULLNAME="Spire OS live"/; s/^export HOST=.*/export HOST="spire"/; s/^export BUILD_SYSTEM=.*/export BUILD_SYSTEM="Ubuntu"/' /etc/casper.conf
grep -q FLAVOUR /etc/casper.conf || echo 'export FLAVOUR="Spire"' >> /etc/casper.conf   # one word: the live system's scripts use it unquoted
# the live user gets the "Install Spire OS" icon on the desktop
mkdir -p /etc/skel/Desktop
[ -x /usr/bin/calamares ] && cp /usr/share/applications/sk-os-install.desktop /etc/skel/Desktop/ && chmod +x /etc/skel/Desktop/sk-os-install.desktop || true
update-desktop-database /usr/share/applications 2>/dev/null || true
systemctl enable power-profiles-daemon irqbalance 2>/dev/null || true
# the login screen is LightDM, for certain (no guessing between display managers)
echo /usr/sbin/lightdm > /etc/X11/default-display-manager
ln -sf /lib/systemd/system/lightdm.service /etc/systemd/system/display-manager.service
systemctl set-default graphical.target
# Docker and the virtual-machine service start when first used, not on every start (faster, and they can't hold it up)
systemctl disable docker.service containerd.service libvirtd.service 2>/dev/null || true
systemctl enable docker.socket libvirtd.socket 2>/dev/null || true
systemctl enable spire-licence-check.timer 2>/dev/null || true
if dpkg -s linux-generic-hwe-24.04 >/dev/null 2>&1; then
  apt-mark auto linux-generic linux-image-generic linux-headers-generic >/dev/null 2>&1 || true
  $APT purge linux-generic linux-image-generic linux-headers-generic >/dev/null 2>&1 || true
  $APT autoremove --purge >/dev/null 2>&1 || true
  echo "  kernels kept: $(ls /boot/vmlinuz-* | xargs -n1 basename | tr '\n' ' ')"
fi
update-initramfs -u -k all

say "tidy up"
apt-get -y autoremove --purge >/dev/null
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /root/.cache
rm -f /usr/sbin/policy-rc.d /etc/machine-id /var/lib/dbus/machine-id
touch /etc/machine-id
echo "Spire OS $VERSION is set up."
