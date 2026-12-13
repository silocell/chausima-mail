#!/usr/bin/env bash
# Sign the newest Spire OS download so people can prove it is really ours and wasn't changed.
# Run it yourself after a build (it asks for a passphrase in a hidden prompt, so it can't be automated):
#   ssh -t ... 'sudo bash ~/su/server/sk-os/sign.sh'
# The first run makes the signing key. The private key never leaves the server. Nothing secret is printed.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
command -v gpg >/dev/null || dnf install -y -q gnupg2
if [ -d /mnt/launchpad-data ]; then PUB=/mnt/launchpad-data/sk-os/public; else PUB=/srv/sk-os/public; fi
[ -e "$PUB/spire-os-latest-amd64.iso" ] || { echo "No finished Spire OS build found yet in $PUB. Sign after a build finishes."; exit 1; }
export GNUPGHOME=/root/.spire-signing; mkdir -p $GNUPGHOME; chmod 700 $GNUPGHOME
if ! gpg --list-secret-keys "Spire OS signing" >/dev/null 2>&1; then
  echo "Making the signing key. You'll be asked to choose a passphrase (hidden). Remember it: it can't be recovered."
  gpg --quick-generate-key "Spire OS signing <signing@chausima.com>" ed25519 sign never
fi
NAME=$(basename "$(readlink -f "$PUB/spire-os-latest-amd64.iso")")
cd "$PUB"
[ -f "$NAME.sha256" ] || sha256sum "$NAME" > "$NAME.sha256"
rm -f "$NAME.sha256.asc"
gpg --armor --detach-sign --output "$NAME.sha256.asc" "$NAME.sha256"
gpg --armor --export "Spire OS signing" > spire-os-signing-key.asc
chmod 644 "$NAME.sha256.asc" spire-os-signing-key.asc
ln -sfn "$NAME.sha256.asc" spire-os-latest-amd64.iso.sha256.asc
if command -v selinuxenabled >/dev/null && selinuxenabled; then chcon -h -t httpd_sys_content_t "$NAME.sha256.asc" spire-os-signing-key.asc spire-os-latest-amd64.iso.sha256.asc 2>/dev/null || true; fi
FP=$(gpg --with-colons --fingerprint "Spire OS signing" | awk -F: '/^fpr/{print $10; exit}')
echo
echo "Signed $NAME"
echo "Public key + signature are on the download folder (.asc files)."
echo "Key fingerprint (safe to publish on the website): $FP"
