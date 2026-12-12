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
# Secure Boot: Ubuntu's Microsoft-signed shim, its signed GRUB and MokManager, kept for the ISO step
mkdir -p "$WORK/efi"
for f in shimx64.efi.signed.latest shimx64.efi.signed shimx64.efi.signed.previous; do [ -f "$CH/usr/lib/shim/$f" ] && { cp "$CH/usr/lib/shim/$f" "$WORK/efi/bootx64.efi"; break; }; done
cp "$CH/usr/lib/shim/mmx64.efi" "$WORK/efi/mmx64.efi" 2>/dev/null || true
cp "$CH/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed" "$WORK/efi/grubx64.efi" 2>/dev/null || true
ls "$WORK/efi"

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
if [ "\$grub_platform" = "pc" ]; then insmod all_video; fi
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
E="$WORK/efi"
if [ -s "$E/bootx64.efi" ] && [ -s "$E/grubx64.efi" ]; then
  # Works with Secure Boot on, like Ubuntu's own ISO: firmware -> shim (signed by Microsoft) -> GRUB (signed by
  # Canonical) -> Ubuntu's signed kernel. The signed GRUB reads /EFI/ubuntu/grub.cfg from the boot partition.
  echo "boot: UEFI with Secure Boot (signed shim + GRUB) and BIOS"
  B="$WORK/boot"; rm -rf "$B"; mkdir -p "$B"
  cp "$IMG/boot/grub/grub.cfg" "$B/grub.cfg"
  dd if=/dev/zero of="$B/efiboot.img" bs=1M count=10 status=none
  mkfs.vfat -F 16 -n SPIRE_EFI "$B/efiboot.img" >/dev/null
  LC_CTYPE=C mmd -i "$B/efiboot.img" ::/EFI ::/EFI/boot ::/EFI/ubuntu
  LC_CTYPE=C mcopy -i "$B/efiboot.img" "$E/bootx64.efi" ::/EFI/boot/bootx64.efi
  LC_CTYPE=C mcopy -i "$B/efiboot.img" "$E/grubx64.efi" ::/EFI/boot/grubx64.efi
  [ -s "$E/mmx64.efi" ] && LC_CTYPE=C mcopy -i "$B/efiboot.img" "$E/mmx64.efi" ::/EFI/boot/mmx64.efi
  LC_CTYPE=C mcopy -i "$B/efiboot.img" "$B/grub.cfg" ::/EFI/ubuntu/grub.cfg
  LC_CTYPE=C mcopy -i "$B/efiboot.img" "$B/grub.cfg" ::/EFI/boot/grub.cfg
  # the same files on the disc itself too (some firmware boots from there)
  mkdir -p "$IMG/EFI/boot" "$IMG/EFI/ubuntu"
  cp "$E/bootx64.efi" "$E/grubx64.efi" "$IMG/EFI/boot/"; [ -s "$E/mmx64.efi" ] && cp "$E/mmx64.efi" "$IMG/EFI/boot/"
  cp "$B/grub.cfg" "$IMG/EFI/ubuntu/grub.cfg"
  # older PCs (BIOS): a small GRUB that reads the same menu
  grub-mkstandalone --format=i386-pc --output="$B/core.img" \
    --install-modules="linux16 linux normal iso9660 biosdisk memdisk search tar ls all_video gfxterm echo test" \
    --modules="linux16 linux normal iso9660 biosdisk search" --locales="" --fonts="" "boot/grub/grub.cfg=$B/grub.cfg"
  cat /usr/lib/grub/i386-pc/cdboot.img "$B/core.img" > "$B/bios.img"
  xorriso -as mkisofs -iso-level 3 -full-iso9660-filenames -volid "SPIRE_OS" -output "$ISO" \
    -eltorito-boot boot/grub/bios.img -no-emul-boot -boot-load-size 4 -boot-info-table --eltorito-catalog boot/grub/boot.cat \
    --grub2-boot-info --grub2-mbr /usr/lib/grub/i386-pc/boot_hybrid.img \
    -eltorito-alt-boot -e EFI/efiboot.img -no-emul-boot \
    -append_partition 2 0xef "$B/efiboot.img" \
    -m "$B/efiboot.img" -m "$B/bios.img" \
    -graft-points "/EFI/efiboot.img=$B/efiboot.img" "/boot/grub/bios.img=$B/bios.img" "$IMG" >/dev/null 2>&1
else
  echo "boot: signed files missing - this ISO needs Secure Boot turned OFF"
  grub-mkrescue -o "$ISO" "$IMG" -- -volid "SPIRE_OS" >/dev/null 2>&1
fi
( cd "$OUT" && sha256sum "$(basename "$ISO")" > "$(basename "$ISO").sha256" )
ls -lh "$OUT"
echo "done: $ISO"
