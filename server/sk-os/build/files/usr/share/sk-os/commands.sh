# Spire OS: Windows and Mac commands in the terminal.
# Type what you'd type on Windows (Command Prompt or PowerShell) or on a Mac, and it does the same thing here.
# Loaded by every terminal (from /etc/bash.bashrc). Only for typing: scripts and programs never see these.
# Type  sk-commands  for the list.  Turn them off for yourself:  touch ~/.no-sk-commands
case $- in *i*) ;; *) return 0 2>/dev/null ;; esac
[ -n "$BASH_VERSION" ] || return 0 2>/dev/null
[ -e "$HOME/.no-sk-commands" ] && return 0

_sk_have() { builtin type -P "$1" >/dev/null 2>&1; }   # a real program, not one of these
_sk_note() { printf '\033[2m(Spire OS: %s)\033[0m\n' "$*" >&2; }
# Windows switches: /S and -s mean the same; this tells whether a switch was given
_sk_flag() { local want="$1" a; shift; for a in "$@"; do [[ "${a,,}" == "/$want" || "${a,,}" == "-$want" ]] && return 0; done; return 1; }
# the arguments that aren't Windows switches (/x)
_sk_args() { local a; _SK_ARGS=(); for a in "$@"; do [[ "$a" =~ ^/[A-Za-z?]{1,3}(:.*)?$ && ! -e "$a" ]] || _SK_ARGS+=("$a"); done; }
_sk_win_path() { local p="${1//\\//}"; [[ "$p" =~ ^[Cc]:(/.*)?$ ]] && p="${p:2}" && p="${p:-/}"; printf '%s' "$p"; }

# ---------------- Windows: Command Prompt ----------------
cls() { clear; }
dir() {
  _sk_args "$@"; local args=() p
  for p in "${_SK_ARGS[@]}"; do args+=("$(_sk_win_path "$p")"); done
  if _sk_flag b "$@"; then command ls -1A "${args[@]}"
  elif _sk_flag s "$@"; then command ls -lAhR --group-directories-first "${args[@]}"
  elif _sk_flag w "$@"; then command ls -CA "${args[@]}"
  else command ls -lAh --group-directories-first "${args[@]}"; fi
}
alias cd..='cd ..'
copy() { _sk_args "$@"; command cp -i "${_SK_ARGS[@]}"; }
xcopy() { _sk_args "$@"; command cp -ri "${_SK_ARGS[@]}"; }
robocopy() { [ $# -ge 2 ] || { echo "robocopy <from folder> <to folder>"; return 1; }; command cp -a "$1/." "$2/"; }
move() { _sk_args "$@"; command mv -i "${_SK_ARGS[@]}"; }
ren() { [ $# -eq 2 ] || { echo "ren <old name> <new name>"; return 1; }; command mv -i -- "$1" "$2"; }
rename() { if [ $# -eq 2 ] && [ -e "$1" ]; then ren "$@"; else command rename "$@"; fi; }
del() {
  _sk_args "$@"; [ ${#_SK_ARGS[@]} -gt 0 ] || { echo "del <file>"; return 1; }
  if _sk_have gio; then gio trash -- "${_SK_ARGS[@]}" && _sk_note "moved to the Bin"; else command rm -i -- "${_SK_ARGS[@]}"; fi
}
erase() { del "$@"; }
md() { command mkdir -p -- "$@"; }
rd() { _sk_args "$@"; if _sk_flag s "$@"; then command rm -rI -- "${_SK_ARGS[@]}"; else command rmdir -- "${_SK_ARGS[@]}"; fi; }
type() {
  # Windows "type file" shows a file; bash's own "type" still works for everything else
  local a all=1; [ $# -gt 0 ] || all=0
  for a in "$@"; do [ -f "$a" ] || all=0; done
  if [ $all = 1 ]; then command cat -- "$@"; else builtin type "$@"; fi
}
more() { if [ -t 0 ] && [ $# -eq 0 ]; then echo "more <file>"; else command less -FRX "$@"; fi; }
where() { local a; for a in "$@"; do builtin type -a -P "$a" 2>/dev/null | grep . || echo "INFO: Could not find \"$a\"."; done; }
findstr() {
  local o=(-n) a rest=()
  for a in "$@"; do case "${a,,}" in /i) o+=(-i) ;; /s) o+=(-r) ;; /v) o+=(-v) ;; /c:*) rest+=("${a:3}") ;; /n|/p) ;; *) rest+=("$a") ;; esac; done
  command grep "${o[@]}" "${rest[@]}"
}
find() {
  # Windows: find "text" file   Linux: find folder -name ...
  if [ $# -ge 2 ] && [ -f "${!#}" ] && [[ "$1" != -* ]] && [ ! -d "$1" ]; then _sk_note "Windows find: searching text"; findstr "$@"
  else command find "$@"; fi
}
tree() { if _sk_have tree; then command tree "$@"; else command find "${1:-.}" -not -path '*/.*' | sed -e 's;[^/]*/;|  ;g' -e 's;|  \([^|]\);+- \1;'; fi; }
fc() { if [ $# -eq 2 ] && [ -f "$1" ] && [ -f "$2" ]; then command diff -u -- "$1" "$2" && echo "FC: no differences encountered"; else builtin fc "$@"; fi; }
comp() { command cmp -- "$@" && echo "Files compare OK"; }
attrib() { command ls -l -- "$@"; }
ver() { . /etc/os-release 2>/dev/null; echo; echo "${PRETTY_NAME:-Spire OS} [Linux $(uname -r)]"; echo; }
winver() { ver; }
systeminfo() {
  . /etc/os-release 2>/dev/null
  printf '%-22s %s\n' "Host Name:" "$(hostname)" "OS Name:" "${PRETTY_NAME:-Spire OS}" "Kernel:" "$(uname -r)" \
    "System Type:" "$(uname -m)" "Processor:" "$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ //')" \
    "Total Memory:" "$(free -h | awk '/^Mem:/{print $2}')" "Available Memory:" "$(free -h | awk '/^Mem:/{print $7}')" \
    "Up Since:" "$(uptime -s 2>/dev/null)"
}
ipconfig() {
  if _sk_flag all "$@"; then command ip addr; nmcli dev show 2>/dev/null | grep -E 'DNS|GATEWAY' ;
  elif _sk_flag flushdns "$@"; then resolvectl flush-caches && echo "Successfully flushed the DNS Resolver Cache.";
  elif _sk_flag release "$@" || _sk_flag renew "$@"; then nmcli networking off && nmcli networking on && echo "Network restarted.";
  else command ip -brief addr; echo; echo "Default Gateway: $(ip route | awk '/^default/{print $3; exit}')"; fi
}
ifconfig() { if _sk_have ifconfig; then command ifconfig "$@"; else command ip addr "$@"; fi; }
ping() {
  # like Windows: 4 pings and stop; -t keeps going; -n 10 (Windows) or -c 10 for 10
  local rest=() cnt="" t=0
  while [ $# -gt 0 ]; do case "$1" in -t|/t) t=1 ;; -n|/n|-c) cnt="$2"; shift ;; *) rest+=("$1") ;; esac; shift; done
  if [ $t = 1 ]; then command ping "${rest[@]}"; else command ping -c "${cnt:-4}" "${rest[@]}"; fi
}
tracert() { if _sk_have traceroute; then command traceroute "$@"; else command tracepath "$@"; fi; }
pathping() { tracert "$@"; }
nslookup() { if _sk_have nslookup; then command nslookup "$@"; else resolvectl query "$@"; fi; }
netstat() { if _sk_have netstat; then command netstat "$@"; else command ss -tunap "$@"; fi; }
tasklist() { command ps -eo pid,user,%cpu,%mem,comm --sort=-%cpu | head -n "${1:-40}"; }
taskkill() {
  local force=0 im="" pid="" a prev=""
  for a in "$@"; do case "${a,,}" in /f|-f) force=1 ;; esac; case "${prev,,}" in /im|-im) im="${a%.exe}" ;; /pid|-pid) pid="$a" ;; esac; prev="$a"; done
  local sig=TERM; [ $force = 1 ] && sig=KILL
  if [ -n "$pid" ]; then command kill -s $sig "$pid" && echo "SUCCESS: Sent termination signal to the process with PID $pid."
  elif [ -n "$im" ]; then command pkill -$sig -i -x "$im" && echo "SUCCESS: Sent termination signal to \"$im\"." || echo "ERROR: The process \"$im\" not found."
  else echo "taskkill /im <name> [/f]   or   taskkill /pid <number> [/f]"; fi
}
shutdown() {
  if _sk_flag s "$@"; then systemctl poweroff
  elif _sk_flag r "$@"; then systemctl reboot
  elif _sk_flag l "$@"; then cinnamon-session-quit --logout --no-prompt 2>/dev/null || loginctl terminate-user "$USER"
  elif _sk_flag h "$@"; then systemctl hibernate
  elif _sk_flag a "$@"; then command shutdown -c
  else command shutdown "$@"; fi
}
title() { printf '\033]0;%s\007' "$*"; }
pause() { read -rsn1 -p "Press any key to continue . . ." ; echo; }
color() { :; }
start() {
  [ $# -gt 0 ] || { command gnome-terminal 2>/dev/null & disown; return; }
  [[ "$1" == '""' || "$1" == "" ]] && shift
  if [ -e "$1" ] || [[ "$1" =~ ^[a-z]+:// ]]; then command xdg-open "$1" >/dev/null 2>&1 & disown
  else "$@" >/dev/null 2>&1 & disown; fi
}
explorer() { command nemo "${1:-.}" >/dev/null 2>&1 & disown; }
notepad() { if _sk_have xed; then command xed "$@" >/dev/null 2>&1 & disown; else command xdg-open "${1:-.}"; fi; }
calc() { command gnome-calculator >/dev/null 2>&1 & disown; }
taskmgr() { command gnome-system-monitor >/dev/null 2>&1 & disown; }
control() { command cinnamon-settings "$@" >/dev/null 2>&1 & disown; }
msconfig() { command cinnamon-settings startup >/dev/null 2>&1 & disown; }
mspaint() { if _sk_have gimp; then command gimp "$@" >/dev/null 2>&1 & disown; else _sk_note "no paint app installed"; fi; }
diskmgmt.msc() { command gnome-disks >/dev/null 2>&1 & disown; }
winget() {
  # Windows' app installer -> the Software store's apps (Flathub)
  local c="${1:-}"; shift 2>/dev/null
  case "${c,,}" in
    search) flatpak search "$@" ;;
    install) _sk_note "installing from Flathub"; flatpak install -y flathub "$@" ;;
    uninstall|remove) flatpak uninstall "$@" ;;
    upgrade|update) flatpak update -y; sudo apt update && sudo apt upgrade ;;
    list) flatpak list --app ;;
    *) echo "winget search <name> | install <name> | uninstall <name> | upgrade | list" ;;
  esac
}
sfc() { _sk_note "checking installed system files"; sudo dpkg --verify; }
chkdsk() { _sk_note "this shows disk health; to repair, run it from a live USB on an unmounted disk"; command lsblk -f; command df -h; }

# ---------------- Windows: PowerShell ----------------
Clear-Host() { clear; }
Get-ChildItem() { dir "$@"; }
Get-Content() { command cat -- "$@"; }
Set-Content() { [ $# -ge 2 ] || { echo "Set-Content <file> <text>"; return 1; }; printf '%s\n' "${@:2}" > "$1"; }
Get-Location() { pwd; }
Set-Location() { cd "$@"; }
Copy-Item() { command cp -ri -- "$@"; }
Move-Item() { command mv -i -- "$@"; }
Remove-Item() { del "$@"; }
New-Item() { local d=0 a f=(); for a in "$@"; do case "${a,,}" in directory) d=1 ;; -itemtype|file) ;; *) f+=("$a") ;; esac; done
  if [ $d = 1 ]; then command mkdir -p -- "${f[@]}"; else command touch -- "${f[@]}"; fi; }
Get-Process() { tasklist "$@"; }
Stop-Process() { local a prev="" ; for a in "$@"; do case "${prev,,}" in -name) command pkill -x "$a" ;; -id) command kill "$a" ;; esac; prev="$a"; done; }
Get-FileHash() {
  local alg=sha256 f=() prev="" a
  for a in "$@"; do if [[ "${prev,,}" == -algorithm ]]; then alg="${a,,}"; elif [[ "${a,,}" != -algorithm && "${a,,}" != -path ]]; then f+=("$(_sk_win_path "$a")"); fi; prev="$a"; done
  command "${alg}sum" -- "${f[@]}" | awk -v A="${alg^^}" '{h=$1; $1=""; sub(/^ /,""); printf "%-10s %s  %s\n", A, toupper(h), $0}'
}
Test-Connection() { ping "$@"; }
Get-Date() { date "$@"; }
Get-Command() { where "$@"; }
Write-Host() { echo "$@"; }
Write-Output() { echo "$@"; }
Invoke-WebRequest() { local u="" o="" prev="" a; for a in "$@"; do case "${prev,,}" in -uri) u="$a" ;; -outfile) o="$a" ;; esac; [[ "$a" =~ :// ]] && u="$a"; prev="$a"; done
  if [ -n "$o" ]; then command curl -fL -o "$o" "$u"; else command curl -fsSL "$u"; fi; }
alias iwr=Invoke-WebRequest gci=Get-ChildItem gc=Get-Content gl=Get-Location sl=Set-Location gps=Get-Process

# Command Prompt ignores capital letters: DIR, CLS, IPCONFIG... work too
for _sk_c in cls dir copy move del erase md rd ren where findstr tree ver systeminfo ipconfig tasklist taskkill tracert \
             start explorer notepad calc taskmgr pause title winget; do
  eval "${_sk_c^^}() { $_sk_c \"\$@\"; }"
done
unset _sk_c

# ---------------- Mac ----------------
open() {
  # open file / folder / link;  open -a "App Name";  open .   (/usr/bin/open is a console tool you won't miss here)
  if [ "$1" = -a ] && [ -n "$2" ]; then
    local app="${2,,}"; app="${app// /-}"; shift 2
    if _sk_have "$app"; then command "$app" "$@" >/dev/null 2>&1 & disown
    else gtk-launch "$app" >/dev/null 2>&1 || _sk_note "couldn't find an app called $app"; fi
    return
  fi
  local a; [ $# -gt 0 ] || set -- .
  for a in "$@"; do [ "$a" = -R ] && continue; command xdg-open "$a" >/dev/null 2>&1 & disown; done
}
_sk_clip_in() { if [ -n "$WAYLAND_DISPLAY" ] && _sk_have wl-copy; then wl-copy; elif _sk_have xclip; then xclip -selection clipboard; elif _sk_have xsel; then xsel -bi; else _sk_note "no clipboard tool"; return 1; fi; }
_sk_clip_out() { if [ -n "$WAYLAND_DISPLAY" ] && _sk_have wl-paste; then wl-paste; elif _sk_have xclip; then xclip -selection clipboard -o; elif _sk_have xsel; then xsel -bo; else _sk_note "no clipboard tool"; return 1; fi; }
pbcopy() { _sk_clip_in; }
pbpaste() { _sk_clip_out; }
say() {
  local text="$*"; [ -n "$text" ] || text="$(cat)"
  if _sk_have spd-say; then spd-say -w -- "$text"; elif _sk_have espeak-ng; then espeak-ng -- "$text"; else _sk_note "no speech voice installed"; fi
}
caffeinate() { if [ $# -gt 0 ]; then systemd-inhibit --what=idle:sleep --why=caffeinate "$@"; else echo "Keeping the computer awake. Ctrl+C to stop."; systemd-inhibit --what=idle:sleep --why=caffeinate sleep infinity; fi; }
sw_vers() { . /etc/os-release 2>/dev/null; printf 'ProductName:\t%s\nProductVersion:\t%s\nBuildVersion:\t%s\n' "${NAME:-Spire OS}" "${VERSION_ID:-}" "$(uname -r)"; }
diskutil() {
  case "${1:-}" in
    list) command lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS ;;
    info) command lsblk -f "${2:-}" ;;
    eject|unmount|unmountDisk) udisksctl unmount -b "$2" && { [ "$1" = eject ] && udisksctl power-off -b "$2"; true; } ;;
    *) echo "diskutil list | info <disk> | eject <disk> | unmount <disk>" ;;
  esac
}
softwareupdate() { case "${1:-}" in -l|--list) apt list --upgradable 2>/dev/null ;; -i|-ia|--install) sudo apt update && sudo apt upgrade ;; *) echo "softwareupdate -l | -ia" ;; esac; }
brew() {
  if [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then /home/linuxbrew/.linuxbrew/bin/brew "$@"; return; fi
  local c="${1:-}"; shift 2>/dev/null
  case "$c" in
    install) _sk_note "Homebrew isn't installed; using apt"; sudo apt install "$@" ;;
    uninstall|remove) sudo apt remove "$@" ;;
    search) apt search "$@" 2>/dev/null ;;
    update) sudo apt update ;;
    upgrade) sudo apt update && sudo apt upgrade ;;
    list) apt list --installed 2>/dev/null ;;
    info) apt show "$@" 2>/dev/null ;;
    *) echo "brew install | uninstall | search | update | upgrade | list | info  (works through apt)" ;;
  esac
}
mdfind() { if _sk_have locate; then command locate -i "$@"; else command find "$HOME" -iname "*$1*" 2>/dev/null; fi; }
ditto() { command cp -a -- "$@"; }
md5() { command md5sum -- "$@"; }
afplay() { if _sk_have cvlc; then cvlc --play-and-exit --quiet "$@" 2>/dev/null; else command xdg-open "$1"; fi; }
screencapture() { if _sk_have gnome-screenshot; then command gnome-screenshot "${1:+--file=$1}"; fi; }
networksetup() { nmcli "${@:-device}"; }
system_profiler() { systeminfo; }

# ---------------- the list ----------------
sk-commands() {
cat <<'T'
Spire OS understands Windows and Mac commands in the terminal.

Windows (Command Prompt)                       Windows (PowerShell)
  cls  dir  cd..  copy  xcopy  robocopy          Clear-Host  Get-ChildItem  Get-Content
  move  ren  del  md  rd  type  more  tree       Get-Location  Set-Location  Copy-Item
  where  findstr  find  fc  attrib               Move-Item  Remove-Item  New-Item
  ver  systeminfo  ipconfig  ping  tracert       Get-Process  Stop-Process  Get-FileHash
  nslookup  netstat  tasklist  taskkill          Test-Connection  Invoke-WebRequest (iwr)
  shutdown /s /r /l  start  explorer  notepad
  calc  taskmgr  control  winget  title  pause

Mac
  open  open -a "App"  pbcopy  pbpaste  say  caffeinate  sw_vers  diskutil list
  softwareupdate -l  brew install  mdfind  ditto  md5  afplay  screencapture

Linux commands still work as normal. Turn these off for yourself:  touch ~/.no-sk-commands
T
}
