#!/usr/bin/env bash
# Spire OS on HEH-Live: builds the Spire OS ISO here (overnight) and serves the download.
#   sudo bash install.sh            set up, then build now (in the background, sharing evenly with YaCy)
#   sudo bash install.sh --no-build set up only
# The ISO is for PCs (x86-64). This server is ARM, so the build runs in a Docker container that imitates a PC
# (QEMU): slow - several hours. In maintenance time it shares the server evenly with YaCy (same CPU weight);
# the websites keep their normal priority. Squashing (the slowest step) runs natively.
# Download:  https://auth.chausima.com/sk-os/sk-os-latest-amd64.iso    progress: .../sk-os/status.json
# The download page is chausima.com/os. Never reloads the firewall.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/sk-os; else DATA=/srv/sk-os; fi
say() { echo "== $*"; }

say "files"
mkdir -p /opt/sk-os "$DATA/public" "$DATA/work"
if systemctl is-active --quiet sk-os-build 2>/dev/null; then
  echo "a build is running now: its files are left alone (the next build uses the new ones)"
  rm -rf /opt/sk-os/next && mkdir -p /opt/sk-os/next && cp -a "$HERE/build" "$HERE/branding" /opt/sk-os/next/
else
  rm -rf /opt/sk-os/src && mkdir -p /opt/sk-os/src && cp -a "$HERE/build" "$HERE/branding" /opt/sk-os/src/
fi
chmod 755 "$DATA" "$DATA/public"
echo "data: $DATA ($(df -h --output=avail "$DATA" | tail -1 | tr -d ' ') free; a build needs about 30 GB)"
command -v docker >/dev/null || { echo "Docker isn't installed"; exit 1; }
command -v mksquashfs >/dev/null || dnf install -y -q squashfs-tools >/dev/null 2>&1 || yum install -y -q squashfs-tools >/dev/null 2>&1 || true
command -v mksquashfs >/dev/null && echo "mksquashfs: $(mksquashfs -version 2>&1 | head -1)" || echo "mksquashfs: not available here - squashing will run in the (slow) PC container"

say "the build command (sk-os-build)"
cat > /usr/local/bin/sk-os-build <<'B'
#!/usr/bin/env bash
# Builds the Spire OS ISO in an x86-64 Ubuntu container and publishes it. Run by sk-os-build.service.
set -uo pipefail
if [ -d /mnt/launchpad-data ]; then DATA=/mnt/launchpad-data/sk-os; else DATA=/srv/sk-os; fi
PUB="$DATA/public"; WORK="$DATA/work"; IN="$DATA/incoming"; LOG="$DATA/build.log"
VERSION="${SKOS_VERSION:-1.0-preview}"
STARTED=$(date -u +%FT%TZ)
status() { # state, stage
  python3 - "$PUB/status.json" "$1" "$2" "$VERSION" "$STARTED" <<'P'
import json, os, sys, time
path, state, stage, version, started = sys.argv[1:]
d = {"state": state, "stage": stage, "version": version, "started": started, "updated": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
# rough time left (minutes) from each stage: the PC-imitating steps are slow, squashing is native
LEFT = [("getting ready", 240), ("tools", 235), ("base system", 225), ("Spire OS files", 200), ("setting up inside", 195),
        ("kernel", 50), ("ready to squash", 45), ("squashing", 40), ("boot menu", 15), ("ISO", 12)]
if state == "building":
    left = next((m for k, m in LEFT if stage.startswith(k) or k in stage), 120)
    d["eta"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + left * 60)); d["minutes_left"] = left
pub = os.path.dirname(path)
iso = os.path.join(pub, "sk-os-latest-amd64.iso")
if os.path.exists(iso):
    real = os.path.realpath(iso)
    d["iso"] = os.path.basename(real); d["size"] = os.path.getsize(real)
    try: d["sha256"] = open(real + ".sha256").read().split()[0]
    except Exception: pass
    d["built"] = time.strftime("%Y-%m-%d", time.gmtime(os.path.getmtime(real)))
open(path + ".new", "w").write(json.dumps(d, indent=1)); os.replace(path + ".new", path)
P
}
fail() { status failed "$1"; echo "FAILED: $1"; sleep 1; tail -60 "$LOG" | sed -E 's#/mnt/[^ ]*#<data>#g' > "$PUB/last-error.txt"; exit 1; }
exec > >(tee "$LOG") 2>&1
FREE=$(df -BG --output=avail "$DATA" | tail -1 | tr -dc 0-9)
[ "${FREE:-0}" -ge 30 ] || fail "not enough disk space (${FREE} GB free, 30 needed)"
status building "getting ready"
# maintenance time (8 pm - 6 am): the build and YaCy share the server evenly - same CPU weight (4096) for both
# containers; YaCy stays on its own schedule (night speed at night, gentle by day)
# PC (x86-64) emulation: the kernel's binfmt_misc + QEMU. Three ways, until one works.
emu_ok() { ls /proc/sys/fs/binfmt_misc/ 2>/dev/null | grep -q 'x86_64'; }
[ -e /proc/sys/fs/binfmt_misc/register ] || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>&1 || true
emu_ok || { echo "emulation: trying tonistiigi/binfmt"; docker run --rm --privileged tonistiigi/binfmt --install amd64 2>&1 | tail -3; }
emu_ok || { echo "emulation: trying qemu-user-static from the package archive"
  dnf install -y -q qemu-user-static 2>&1 | tail -2 || dnf install -y -q --enablerepo='*EPEL*' qemu-user-static 2>&1 | tail -2
  systemctl restart systemd-binfmt 2>&1 | tail -1; }
emu_ok || { echo "emulation: trying multiarch/qemu-user-static"; docker run --rm --privileged multiarch/qemu-user-static --reset -p yes 2>&1 | tail -3; }
emu_ok || fail "couldn't set up PC (x86-64) emulation - see build.log on the server"
echo "emulation: $(ls /proc/sys/fs/binfmt_misc/ | grep x86_64 | head -1) is on"
# a quick check that a PC program really runs
docker run --rm --platform linux/amd64 ubuntu:24.04 uname -m 2>&1 | tail -1 | grep -q x86_64 || fail "PC emulation is on, but a PC container didn't run - see build.log"
[ -d /opt/sk-os/next ] && { rm -rf /opt/sk-os/src; mv /opt/sk-os/next /opt/sk-os/src; }
rm -f "$PUB/last-error.txt"
# SELinux (Oracle Linux) only lets a container write to folders labelled for it: ":Z" does that
VOL=""; docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q selinux && VOL=",Z"
echo "SELinux labels for the container: ${VOL:-not needed}"
mountpoint -q "$WORK" && umount "$WORK" 2>/dev/null || true
rm -rf "$WORK" "$IN"; mkdir -p "$WORK" "$IN"
# the build makes device files and runs programs in its folder: if the data disk forbids that (nodev/noexec),
# build inside a 45 GB disk image on it instead (sparse: only uses what's written; deleted afterwards)
if findmnt -no OPTIONS -T "$DATA" | grep -qE '(^|,)(nodev|noexec)(,|$)'; then
  echo "data disk is nodev/noexec: building inside a disk image"
  rm -f "$DATA/work.img"; truncate -s 45G "$DATA/work.img" && mkfs.ext4 -q -F "$DATA/work.img" && mount -o loop "$DATA/work.img" "$WORK" || fail "couldn't make the build disk"
fi
run() { # phase
  ( while sleep 30; do [ -f "$IN/.stage" ] && status building "$(cat "$IN/.stage")"; done ) & local w=$!
  docker run --rm --privileged --platform linux/amd64 --name sk-os-build --cpu-shares 4096 \
    -e SKOS_VERSION="$VERSION" -e SKOS_WORK=/work -e SKOS_OUT=/out -e SKOS_STATUS=/out/.stage -e SKOS_PHASE="$1" \
    -v /opt/sk-os/src:/src:ro$VOL -v "$WORK":/work${VOL/,/:} -v "$IN":/out${VOL/,/:} ubuntu:24.04 bash /src/build/build.sh
  local rc=$?; kill $w 2>/dev/null; return $rc
}
if command -v mksquashfs >/dev/null; then
  run prepare || fail "building the system (see build.log on the server)"
  status building "squashing the system (native)"
  mksquashfs "$WORK/chroot" "$WORK/image/casper/filesystem.squashfs" -noappend -comp xz -Xbcj x86 -b 1M -quiet \
    -wildcards -e boot/grub 'var/cache/apt/archives/*.deb' || fail "squashing"
  rm -rf "$WORK/chroot"
  run iso || fail "making the ISO"
else
  run all || fail "building (see build.log on the server)"
fi
ISO=$(ls "$IN"/*.iso 2>/dev/null | head -1); [ -n "$ISO" ] || fail "no ISO came out"
mv "$ISO" "$ISO.sha256" "$PUB/" 2>/dev/null || mv "$ISO" "$PUB/"
NAME=$(basename "$ISO")
( cd "$PUB" && [ -f "$NAME.sha256" ] || sha256sum "$NAME" > "$NAME.sha256" )
ln -sfn "$NAME" "$PUB/sk-os-latest-amd64.iso"; ln -sfn "$NAME.sha256" "$PUB/sk-os-latest-amd64.iso.sha256"
ln -sfn "$NAME" "$PUB/spire-os-latest-amd64.iso"
# files moved in from the build keep the build folder's SELinux label and owner-only permissions, and then Caddy
# can't read them (the download link answers 403 while status.json, written here, works): give them the web label
chmod 644 "$PUB/$NAME" "$PUB/$NAME.sha256" 2>/dev/null || true
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -t httpd_sys_content_t "$PUB/$NAME" "$PUB/$NAME.sha256" 2>/dev/null || true
  chcon -h -t httpd_sys_content_t "$PUB"/*latest* 2>/dev/null || true; fi   # the "latest" links too (a 0 KB download otherwise)
# keep the newest two builds
ls -t "$PUB"/sk-os-*-amd64.iso "$PUB"/spire-os-*-amd64.iso 2>/dev/null | grep -v latest | tail -n +3 | while read -r old; do rm -f "$old" "$old.sha256"; done
mountpoint -q "$WORK" && umount "$WORK"; rm -f "$DATA/work.img"
rm -rf "$WORK" "$IN"
status ready "done"
echo "Spire OS $VERSION is ready: $PUB/$NAME"
B
chmod 755 /usr/local/bin/sk-os-build
cat > /etc/systemd/system/sk-os-build.service <<'U'
[Unit]
Description=Build the Spire OS ISO (imitates a PC on this ARM server; shares evenly with YaCy)
After=docker.service network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/bin/sk-os-build
Nice=0
IOSchedulingClass=best-effort
IOSchedulingPriority=4
TimeoutStartSec=16h
U
systemctl daemon-reload

say "Caddy: https://auth.chausima.com/sk-os/ (the downloads only)"
CF=/etc/caddy/Caddyfile
cp $CF $CF.before-sk-os
python3 - "$CF" "$DATA/public" <<'PY'
import sys, re
p, pub = sys.argv[1], sys.argv[2]; s = open(p).read()
# an older Spire OS route is replaced (re-running the installer updates it)
s = re.sub(r"\t# sk-os-route:.*?\n\t}\n", "", s, flags=re.S)
m = re.search(r"(?m)^[ \t]*# sk-gallery-route", s) or re.search(r"(?m)^[ \t]*# chausima-search: only the JSON search answer from YaCy\n", s) or \
    re.search(r"(?m)^[^\n#]*hehs-live\.duckdns\.org[^\n]*\{[ \t]*\n", s)
if not m:
    print("Caddy: couldn't find where auth.chausima.com is set up"); sys.exit(1)
add = f"""\t# sk-os-route: Spire OS downloads (built by sk-os-build)
\thandle_path /sk-os/* {{
\t\theader Access-Control-Allow-Origin "*"
\t\t@status path /status.json
\t\theader @status Cache-Control "no-store"
\t\t@iso path *.iso *.sha256
\t\theader @iso Content-Disposition "attachment"
\t\theader @iso Content-Type "application/octet-stream"
\t\troot * {pub}
\t\tfile_server
\t}}
"""
pos = m.start() if "#" in m.group(0)[:20] else m.end()
s = s[:pos] + add + s[pos:]
open(p, "w").write(s); print("Caddy: Spire OS route added")
PY
find "$DATA/public" -maxdepth 1 -type f \( -name '*.iso' -o -name '*.sha256' -o -name '*.json' -o -name '*.txt' \) -exec chmod 644 {} +
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -R -t httpd_sys_content_t "$DATA/public" 2>/dev/null || true; fi
if caddy validate --config $CF --adapter caddyfile >/dev/null 2>&1 && systemctl reload caddy; then echo "Caddy reloaded"
else cp $CF.before-sk-os $CF; systemctl reload caddy; echo "Caddy: didn't validate - put back"; exit 1; fi
[ -f "$DATA/public/status.json" ] || echo '{"state": "waiting", "stage": "not built yet"}' > "$DATA/public/status.json"
sleep 2
echo "status from outside: $(curl -s https://auth.chausima.com/sk-os/status.json | tr -d '\n' | head -c 200)"
if [ -e "$DATA/public/sk-os-latest-amd64.iso" ]; then
  code=$(curl -s -o /dev/null -r 0-1023 -w '%{http_code}' https://auth.chausima.com/sk-os/sk-os-latest-amd64.iso || true)
  case "$code" in 200|206) echo "download link: working ($code)";; *) echo "download link: NOT working (answer $code)";; esac
else echo "download link: no ISO built yet"; fi

if [ "${1:-}" != "--no-build" ]; then
  say "building now (in the background, sharing the server evenly with YaCy; several hours)"
  if systemctl is-active --quiet sk-os-build; then
    echo "a build is already running - leaving it to finish"
  else
    systemctl reset-failed sk-os-build 2>/dev/null || true
    echo '{"state": "building", "stage": "getting ready"}' > "$DATA/public/status.json"
    systemctl start --no-block sk-os-build
  fi
  [ -f "$DATA/public/last-error.txt" ] && { echo "(the last build failed - the end of its log:)"; tail -8 "$DATA/public/last-error.txt"; }
  echo
  echo "Spire OS IS BUILDING on the server - you can close this now."
  echo "Progress and the expected finish time: chausima.com/os"
fi
