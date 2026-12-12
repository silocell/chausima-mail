#!/usr/bin/env bash
# Builds the Spire OS live/install ISO from Ubuntu 24.04 LTS ("noble") packages.
#   sudo ./build/build.sh            -> out/spire-os-<version>-amd64.iso
# Runs on an Ubuntu 24.04 machine (GitHub's ubuntu-24.04 runners). Needs about 25 GB free and an internet connection.
# Steps: debootstrap a base system -> set it up inside a chroot (build/chroot.sh) -> squash it -> make a
# bootable ISO (BIOS and UEFI) with GRUB.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${SKOS_VERSION:-1.0-preview}"
SUITE=noble
MIRROR="${SKOS_MIRROR:-http://archive.ubuntu.com/ubuntu}"
WORK="${SKOS_WORK:-/tmp/skos-build}"
CH="$WORK/chroot"; IMG="$WORK/image"; OUT="${SKOS_OUT:-$HERE/out}"
say() { echo; echo "===== $* ====="; [ -n "${SKOS_STATUS:-}" ] && echo "$*" > "$SKOS_STATUS" || true; }

cleanup() {
  for m in dev/pts dev proc sys run; do umount -lf "$CH/$m" 2>/dev/null || true; done
}
trap cleanup EXIT

PHASE="${SKOS_PHASE:-all}"   # all | prepare (stop before squashing) | iso (squashfs already made)
say "tools"
apt-get update -qq
apt-get install -y -qq debootstrap squashfs-tools xorriso grub-pc-bin grub-efi-amd64-bin grub-common mtools dosfstools librsvg2-bin >/dev/null

if [ "$PHASE" != iso ]; then
say "base system (debootstrap $SUITE)"
mkdir -p "$WORK"; find "$WORK" -mindepth 1 -maxdepth 1 -exec rm -rf {} +   # empty it (it may be a mount point that cannot be removed)
mkdir -p "$CH" "$IMG/casper" "$IMG/boot/grub" "$OUT"
debootstrap --arch=amd64 --variant=minbase "$SUITE" "$CH" "$MIRROR" >/dev/null

say "Spire OS files"
cp -a "$HERE/build/files/." "$CH/"
mkdir -p "$CH/usr/share/sk-os" "$CH/usr/share/backgrounds/sk-os" "$CH/usr/share/pixmaps" "$CH/usr/share/icons/hicolor/256x256/apps"
rsvg-convert -w 1920 -h 1080 "$HERE/branding/wallpaper.svg" -o "$CH/usr/share/backgrounds/sk-os/sk-os.png"
rsvg-convert -w 256 "$HERE/branding/logo.svg" -o "$CH/usr/share/pixmaps/sk-os.png"
cp "$CH/usr/share/pixmaps/sk-os.png" "$CH/usr/share/icons/hicolor/256x256/apps/sk-os.png"
cp "$CH/usr/share/pixmaps/sk-os.png" "$CH/usr/share/icons/hicolor/256x256/apps/sk-design.png"
cp "$CH/usr/share/pixmaps/sk-os.png" "$CH/usr/share/icons/hicolor/256x256/apps/sk-machines.png"
cp "$HERE/branding/logo.svg" "$CH/usr/share/sk-os/logo.svg"
rsvg-convert -w 210 "$HERE/branding/splash.svg" -o "$CH/usr/share/sk-os/splash.png"
echo "$VERSION" > "$CH/usr/share/sk-os/version"
rsvg-convert -w 128 "$HERE/branding/logo.svg" -o "$CH/etc/calamares/branding/skos/logo.png"
rsvg-convert -w 800 "$HERE/branding/wallpaper.svg" -o "$CH/etc/calamares/branding/skos/welcome.png"

say "setting up inside (packages, desktop, branding)"
for m in dev dev/pts proc sys run; do mkdir -p "$CH/$m"; mount --bind "/$m" "$CH/$m"; done
cp "$HERE/build/chroot.sh" "$CH/tmp/chroot.sh"
SKOS_VERSION="$VERSION" SKOS_MIRROR="$MIRROR" chroot "$CH" /bin/bash /tmp/chroot.sh
rm -f "$CH/tmp/chroot.sh"
cleanup

say "kernel and the squashed system"
KV=$(ls "$CH"/boot/vmlinuz-* | sed 's#.*/vmlinuz-##' | sort -V | tail -1)   # the newest kernel (the HWE one, if installed)
cp "$CH/boot/vmlinuz-$KV" "$IMG/casper/vmlinuz"
cp "$CH/boot/initrd.img-$KV" "$IMG/casper/initrd"
echo "kernel: $KV"
chroot "$CH" dpkg-query -W --showformat='${Package} ${Version}\n' > "$IMG/casper/filesystem.manifest"
du -sx --block-size=1 "$CH" | cut -f1 > "$IMG/casper/filesystem.size"
[ "$PHASE" = prepare ] && { say "ready to squash"; exit 0; }
fi
if [ "$PHASE" = all ]; then
mksquashfs "$CH" "$IMG/casper/filesystem.squashfs" -noappend -comp xz -Xbcj x86 -b 1M -quiet -wildcards -e boot/grub 'var/cache/apt/archives/*.deb'
fi
mkdir -p "$IMG/boot/grub" "$OUT"
echo "squashfs: $(du -h "$IMG/casper/filesystem.squashfs" | cut -f1)"

say "boot menu"
touch "$IMG/sk-os"
mkdir -p "$IMG/.disk"; echo "Spire OS $VERSION amd64 ($(date -u +%Y%m%d))" > "$IMG/.disk/info"
cat > "$IMG/boot/grub/grub.cfg" <<EOF
search --set=root --file /sk-os
insmod all_video
set default="0"
set timeout=8
set color_normal=white/black
set menu_color_highlight=black/light-cyan
menuentry "Try or install Spire OS $VERSION" {
   linux /casper/vmlinuz boot=casper quiet splash loglevel=3 systemd.show_status=false rd.systemd.show_status=false rd.udev.log_level=3 udev.log_level=3 vt.global_cursor_default=0 ---
   initrd /casper/initrd
}
menuentry "Spire OS (safe graphics)" {
   linux /casper/vmlinuz boot=casper nomodeset quiet splash loglevel=3 systemd.show_status=false rd.systemd.show_status=false rd.udev.log_level=3 udev.log_level=3 vt.global_cursor_default=0 ---
   initrd /casper/initrd
}
menuentry "Spire OS (show what is starting - for fixing problems)" {
   linux /casper/vmlinuz boot=casper systemd.show_status=true ---
   initrd /casper/initrd
}
EOF

say "ISO"
ISO="$OUT/spire-os-$VERSION-amd64.iso"
grub-mkrescue -o "$ISO" "$IMG" -- -volid "SPIRE_OS" >/dev/null 2>&1
( cd "$OUT" && sha256sum "$(basename "$ISO")" > "$(basename "$ISO").sha256" )
ls -lh "$OUT"
echo "done: $ISO"
