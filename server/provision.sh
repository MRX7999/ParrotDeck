#!/bin/bash
# ParrotDeck provisioner: Debian 13 -> Parrot OS + Hyprland (Cyberpunk) + passkey gateway.
# Runs as root. Idempotent: finished steps are recorded in $STATE and skipped on re-run.
# Usage: provision.sh install | finish
set -Eeuo pipefail
umask 022
export LC_ALL=C.UTF-8 DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a APT_LISTCHANGES_FRONTEND=none TERM="${TERM:-dumb}"
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT=/opt/parrotdeck
STATE=/var/lib/parrotdeck
SRC="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$STATE/done" "$ROOT/bin"
# shellcheck disable=SC1091
. "$SRC/deck.env"
: "${DECK_HOST:?}" "${DECK_USER:=parrot}" "${DECK_EDITION:=hyprland}" "${DECK_TZ:=UTC}"
: "${DECK_ACME:=1}"

KEYRING_URL=https://deb.parrot.sh/parrot/pool/main/p/parrot-archive-keyring/parrot-archive-keyring_2024.12_all.deb
KEYRING_SHA=188c74cf726fad499ec416dc6b7dcd9718800aa7178290c10ef7040aea9b5272
RDP_VERSION=0.1.11
RDP_URL="https://github.com/MuNeNiCK/hypr-rdp/releases/download/v${RDP_VERSION}/hypr-rdp-v${RDP_VERSION}-x86_64-linux.tar.gz"
RDP_SHA=a1e1290275b1b6bbf9cd1a86be0612ee65e1daf0682a8253c366756dab2c755a

status() { # state step message
  printf '{"state":"%s","step":"%s","message":"%s","time":%s}\n' "$1" "$2" "$3" "$(date +%s)" > "$STATE/status.json.tmp"
  mv -f "$STATE/status.json.tmp" "$STATE/status.json"
  echo "=== [$(date +%T)] $1/$2: $3"
}
CURRENT=start
# Only the main shell reports: a failure inside $(...) reaches it anyway if it matters, and must not print into the captured text.
trap 'c=$?; [ "$BASH_SUBSHELL" != 0 ] || status failed "$CURRENT" "line $LINENO: exit code $c"' ERR

step() { # name title function
  CURRENT=$1
  if [ -e "$STATE/done/$1" ]; then echo "--- $1: already done"; return 0; fi
  status running "$1" "$2"
  "$3"
  touch "$STATE/done/$1"
}

apt_() {
  local n
  for n in 1 2 3; do
    if apt-get -y -o DPkg::Lock::Timeout=600 -o Acquire::Retries=5 \
       -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"; then return 0; fi
    echo "apt attempt $n failed: $*"
    dpkg --configure -a || true
    sleep $((n * 10))
  done
  return 1
}

fetch() { # url sha256 dest
  curl -fsSL --retry 5 --retry-all-errors -o "$3" "$1"
  echo "$2  $3" | sha256sum -c --quiet -
}

do_base() {
  grep -q '^ID=debian' /etc/os-release && grep -q '^VERSION_ID="13"' /etc/os-release || grep -q '^ID=parrot' /etc/os-release
  timedatectl set-timezone "$DECK_TZ" || true
  systemctl disable --now unattended-upgrades.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
  if ! swapon --show | grep -q . && [ ! -e /swapfile ]; then
    fallocate -l 4G /swapfile && chmod 600 /swapfile && mkswap -q /swapfile && swapon /swapfile
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi
  apt_ update
  apt_ install ca-certificates curl gnupg nftables
}

do_repo() {
  fetch "$KEYRING_URL" "$KEYRING_SHA" /tmp/parrot-keyring.deb
  apt_ install /tmp/parrot-keyring.deb
  mkdir -p "$STATE/apt-backup"
  cp -a /etc/apt/sources.list /etc/apt/sources.list.d "$STATE/apt-backup/" 2>/dev/null || true
  rm -f /etc/apt/sources.list.d/debian*.sources /etc/apt/sources.list.d/debian*.list /etc/apt/mirrors/*.list
  : > /etc/apt/sources.list
  cat > /etc/apt/sources.list.d/parrot.sources <<'SRC'
Types: deb
URIs: https://deb.parrot.sh/parrot/
Suites: echo echo-backports
Components: main contrib non-free non-free-firmware
Enabled: yes
Signed-By: /usr/share/keyrings/parrot-archive-keyring.gpg

Types: deb
URIs: https://mirror.parrot.sh/direct/parrot/
Suites: echo-security
Components: main contrib non-free non-free-firmware
Enabled: yes
Signed-By: /usr/share/keyrings/parrot-archive-keyring.gpg
SRC
  # cloud-init must not restore the Debian repositories on the next boot.
  mkdir -p /etc/cloud/cloud.cfg.d
  echo 'apt_preserve_sources_list: true' > /etc/cloud/cloud.cfg.d/99-parrotdeck.cfg
  apt_ update
}

do_core() {
  apt_ full-upgrade
  apt_ install base-files parrot-core openssh-server sudo rsync jq
  apt_ install --reinstall base-files
  grep -q '^ID=parrot' /etc/os-release
}

do_kernel() {
  # Debian's cloud kernel ships without DRM, so Hyprland has no display device on it.
  apt_ install "linux-image-$(dpkg --print-architecture)"
  # Drop the new cloud build so GRUB boots the full kernel; the running one stays as a spare until then.
  # DigitalOcean's own image has no cloud kernel at all, and dpkg-query calls an empty list an error.
  local p
  for p in $(dpkg-query -W -f '${db:Status-Abbrev} ${Package}\n' 'linux-image-*cloud*' 2>/dev/null | awk '/^ii/{print $2}' || true); do
    [ "$p" = "linux-image-$(uname -r)" ] || apt_ purge "$p"
  done
  update-grub
}

do_desktop() {
  echo 'lightdm shared/default-x-display-manager select lightdm' | debconf-set-selections || true
  apt_ install parrot-desktop-hyprland
  apt_ install wayvnc wtype pipewire pipewire-pulse wireplumber pulseaudio-utils \
    libva2 libxkbcommon0 libpam0g libgbm1 fuse3 dbus-user-session libpam-systemd xkb-data \
    fonts-noto-color-emoji swaybg
  systemctl disable lightdm.service sddm.service gdm3.service 2>/dev/null || true
  rm -f /etc/systemd/system/display-manager.service
  systemctl set-default multi-user.target
  # A server must never suspend; NetworkManager must not take over the cloud NIC.
  systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target
  mkdir -p /etc/NetworkManager/conf.d
  printf '[keyfile]\nunmanaged-devices=interface-name:eth*;interface-name:en*\n' > /etc/NetworkManager/conf.d/10-parrotdeck.conf
  systemctl disable NetworkManager-wait-online.service bluetooth.service ModemManager.service cups.service 2>/dev/null || true
}

do_rdp() {
  if [ -x "$SRC/hypr-rdp" ]; then
    install -m755 "$SRC/hypr-rdp" "$ROOT/bin/hypr-rdp"
  elif [ "$(dpkg --print-architecture)" = amd64 ]; then
    fetch "$RDP_URL" "$RDP_SHA" /tmp/hypr-rdp.tgz
    rm -rf /tmp/hypr-rdp.d && mkdir /tmp/hypr-rdp.d && tar xzf /tmp/hypr-rdp.tgz -C /tmp/hypr-rdp.d
    install -m755 "$(find /tmp/hypr-rdp.d -type f -name hypr-rdp | head -1)" "$ROOT/bin/hypr-rdp"
  else
    echo 'no hypr-rdp binary for this architecture; RDP stays off'
    return 0
  fi
  ldd "$ROOT/bin/hypr-rdp" | tee /dev/stderr | { ! grep -q 'not found'; }
}

do_tor() {
  apt_ install tor
  # The stock instance is not needed: ours is separate, so AnonSurf and friends can keep theirs.
  systemctl disable --now tor.service tor@default.service 2>/dev/null || true
  [ -d /etc/tor/instances/parrotdeck ] || tor-instance-create parrotdeck
  # The droplet's address is no secret, so the short non-anonymous circuit is used: half the hops, half the delay.
  cat > /etc/tor/instances/parrotdeck/torrc <<'RC'
SocksPort 0
HiddenServiceNonAnonymousMode 1
HiddenServiceSingleHopMode 1
HiddenServiceDir /var/lib/tor-instances/parrotdeck/onion
HiddenServiceVersion 3
HiddenServicePort 443 127.0.0.1:443
HiddenServicePort 22 127.0.0.1:22
HiddenServicePort 3389 127.0.0.1:3389
RC
}

do_guest() {
  apt_ install sshfs wl-clipboard pulseaudio-utils xdg-utils xdg-user-dirs libnotify-bin
  # Lets sudo and other users see the shared folders too.
  grep -q '^user_allow_other' /etc/fuse.conf || echo user_allow_other >> /etc/fuse.conf
}

do_user() {
  getent group parrotdeck >/dev/null || groupadd --system parrotdeck
  id parrotdeck >/dev/null 2>&1 || useradd --system -g parrotdeck -d "$STATE/gateway" -s /usr/sbin/nologin parrotdeck
  id "$DECK_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$DECK_USER"
  usermod -aG sudo,video,render,input,audio "$DECK_USER"
  # Needed for sudo and the lock screen only: SSH passwords are off. The app reads it over SSH.
  if [ ! -s "$STATE/user-password" ]; then
    ( umask 077; head -c 200 /dev/urandom | tr -dc 'a-hjkmnp-z2-9' | cut -c1-14 > "$STATE/user-password" )
    [ "$(tr -d '\n' < "$STATE/user-password" | wc -c)" -ge 12 ]
    printf '%s:%s\n' "$DECK_USER" "$(cat "$STATE/user-password")" | chpasswd
  fi
  local h; h=$(getent passwd "$DECK_USER" | cut -d: -f6)
  install -d -o "$DECK_USER" -g "$DECK_USER" "$h/.config" "$h/.config/hypr" "$h/.ssh"
  chmod 700 "$h/.ssh"
  [ -s /root/.ssh/authorized_keys ] && install -m600 -o "$DECK_USER" -g "$DECK_USER" /root/.ssh/authorized_keys "$h/.ssh/authorized_keys"
  printf 'lock_timeout=0\ndisplay_timeout=0\nsuspend_timeout=0\n' > "$h/.config/hypr/hypridle.settings"
  touch "$h/.config/hypr/local.lua"
  grep -q 'parrotdeck.lua' "$h/.config/hypr/local.lua" || printf '\ndofile("/etc/parrotdeck/parrotdeck.lua")\n' >> "$h/.config/hypr/local.lua"
  chown -R "$DECK_USER:$DECK_USER" "$h/.config/hypr"
  # Folders of the Mac and iPad appear here while the app is connected.
  install -d -o "$DECK_USER" -g "$DECK_USER" "$h/Shared" "$h/.config/gtk-3.0"
  grep -qs "file://$h/Shared" "$h/.config/gtk-3.0/bookmarks" || printf 'file://%s/Shared Shared\n' "$h" >> "$h/.config/gtk-3.0/bookmarks"
  chown "$DECK_USER:$DECK_USER" "$h/.config/gtk-3.0/bookmarks"
}

do_services() {
  local uid; uid=$(id -u "$DECK_USER")
  mkdir -p /etc/parrotdeck /etc/ssh/sshd_config.d
  install -m755 "$SRC/parrotdeck-gw-$(dpkg --print-architecture)" "$ROOT/bin/parrotdeck-gw"
  install -m755 "$SRC/files/deck-output" "$ROOT/bin/deck-output"
  install -m755 "$SRC/files/deck-enroll" "$ROOT/bin/deck-enroll"
  install -m755 "$SRC/files/deck-wallpaper" "$ROOT/bin/deck-wallpaper"
  install -m755 "$SRC/files/deck-onion" "$ROOT/bin/deck-onion"
  install -m755 "$SRC/files/deck-device" "$ROOT/bin/deck-device"
  install -m755 "$SRC/files/deck-share" "$ROOT/bin/deck-share"
  install -m755 "$SRC/files/deck-open" /usr/local/bin/deck-open
  install -Dm644 "$SRC/files/deck-open.desktop" /usr/local/share/applications/deck-open.desktop
  install -Dm644 "$SRC/files/deck-open.desktop" /usr/share/Thunar/sendto/deck-open.desktop
  update-desktop-database /usr/local/share/applications 2>/dev/null || true
  install -m644 "$SRC/files/parrotdeck.lua" /etc/parrotdeck/parrotdeck.lua
  mkdir -p /etc/xkb/symbols
  install -m644 "$SRC/files/xkb-deck" /etc/xkb/symbols/deck
  install -m644 "$SRC/files/firewall.nft" /etc/parrotdeck/firewall.nft
  local f
  for f in parrotdeck-session parrotdeck-gateway parrotdeck-helper parrotdeck-firewall parrotdeck-finish parrotdeck-tools; do
    sed -e "s/@@USER@@/$DECK_USER/g" -e "s/@@UID@@/$uid/g" "$SRC/files/$f.service" > "/etc/systemd/system/$f.service"
  done
  install -m644 "$SRC/files/deck-vnc.service" "$SRC/files/deck-rdp.service" "$SRC/files/deck-guest.service" "$SRC/files/deck-wallpaper.service" /etc/systemd/user/
  mkdir -p /etc/systemd/user/cyberpunk-session.target.wants
  ln -sf ../deck-vnc.service /etc/systemd/user/cyberpunk-session.target.wants/deck-vnc.service
  ln -sf ../deck-wallpaper.service /etc/systemd/user/cyberpunk-session.target.wants/deck-wallpaper.service
  ln -sf ../deck-guest.service /etc/systemd/user/cyberpunk-session.target.wants/deck-guest.service
  printf 'd /run/parrotdeck 0755 root root -\nd /run/parrotdeck/vnc 2770 %s parrotdeck -\nd /run/parrotdeck/rdp 0750 root %s -\nd /run/parrotdeck/gw 0750 parrotdeck parrotdeck -\n' \
    "$DECK_USER" "$DECK_USER" > /etc/tmpfiles.d/parrotdeck.conf
  install -d -m700 -o parrotdeck -g parrotdeck "$STATE/gateway"
  cat > /etc/parrotdeck/gateway.env <<ENV
DECK_HOST=$DECK_HOST
DECK_USER=$DECK_USER
DECK_UID=$uid
DECK_ACME=$DECK_ACME
DECK_STATE=$STATE/gateway
DECK_VNC=/run/parrotdeck/vnc/vnc.sock
${DECK_ORIGIN:+DECK_ORIGIN=$DECK_ORIGIN}
ENV
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n' > /etc/ssh/sshd_config.d/10-parrotdeck.conf
  sshd -t
  mkdir -p "$ROOT/provision"
  [ "$SRC" = "$ROOT/provision" ] || cp -a "$SRC/." "$ROOT/provision/"
  # hyprpolkitagent already owns this role; the stock wrapper only knows the KDE agent and restarts forever.
  [ ! -x /usr/libexec/hyprpolkitagent ] || ln -sf /dev/null /etc/systemd/user/cyberpunk-desktop@polkit.service
  systemctl daemon-reload
  systemctl mask getty@tty1.service
  if [ -n "${DECK_ONION_CLIENT:-}" ]; then "$ROOT/bin/deck-onion" add ${DECK_ONION_CLIENT}; fi
  systemctl enable ssh.service parrotdeck-firewall parrotdeck-helper parrotdeck-gateway parrotdeck-session parrotdeck-finish
}

install_all() {
  step base     "Preparing Debian 13"               do_base
  step repo     "Adding Parrot repositories"    do_repo
  step core     "Converting Debian to Parrot OS"     do_core
  step kernel   "Installing the full Parrot kernel"      do_kernel
  step desktop  "Installing the Hyprland desktop"  do_desktop
  step rdp      "Installing the RDP server"              do_rdp
  step tor      "Setting up the Tor backup channel"           do_tor
  step guest    "Installing guest additions"                do_guest
  rm -f "$STATE/done/user" # cheap and idempotent: brings new settings to machines installed earlier
  step user     "Configuring the user"             do_user
  rm -f "$STATE/done/services" "$STATE/ready"
  step services "Passkey gateway, session and firewall"     do_services
  apt-get clean || true
  if [ -e "$STATE/done/reboot" ]; then # Re-run on an installed machine: no reboot needed.
    systemd-tmpfiles --create /etc/tmpfiles.d/parrotdeck.conf
    # The user's systemd outlives the desktop session and would not see new units otherwise.
    systemctl --user -M "$DECK_USER@" daemon-reload || true
    systemctl restart parrotdeck-firewall parrotdeck-helper parrotdeck-gateway parrotdeck-session
    systemctl --no-block restart parrotdeck-finish
    return 0
  fi
  CURRENT=reboot
  status running reboot "Rebooting into Parrot OS"
  # A background job would be killed together with this unit, so systemd itself owns the reboot.
  systemd-run --quiet --collect --on-active=3 --unit=parrotdeck-reboot systemctl reboot
}

finish() {
  [ -e "$STATE/ready" ] && exit 0
  CURRENT=verify
  status running verify "Checking the desktop"
  local i ok=0 why=
  case "$(uname -r)" in *cloud*) echo "still on the cloud kernel: $(uname -r)"; false ;; esac
  touch "$STATE/done/reboot"
  for i in $(seq 1 150); do
    if [ ! -S /run/parrotdeck/vnc/vnc.sock ]; then why='the Hyprland desktop did not start'
    else
      why=$(curl -sS --max-time 3 --unix-socket /run/parrotdeck/gw/gw.sock http://gw/healthz 2>&1) || why="the gateway does not answer: $why"
      if [ "$why" = ok ]; then ok=1; break; fi
    fi
    sleep 2
  done
  if [ "$ok" != 1 ]; then
    systemctl --no-pager status parrotdeck-session parrotdeck-gateway || true
    tail -n 40 "$(getent passwd "$DECK_USER" | cut -d: -f6)/.local/state/cyberpunk/session.log" || true
    status failed verify "$(printf %s "$why" | tr -d '"\\' | tr '\n' ' ' | cut -c1-300)"
    trap - ERR; exit 1
  fi
  # The full kernel has booted, so the DRM-less cloud one can go.
  apt-get -y purge 'linux-image-*cloud*' || true
  touch "$STATE/ready"
  status ready ready "Parrot OS is ready"
  if [ "$DECK_EDITION" = security ]; then systemctl start --no-block parrotdeck-tools.service; fi
}

case "${1:-install}" in
  install) install_all ;;
  finish) finish ;;
  tools)
    echo running > "$STATE/tools"
    if apt_ update && apt_ install parrot-tools-full; then echo ready > "$STATE/tools"; apt-get clean || true
    else echo failed > "$STATE/tools"; exit 1; fi ;;
  *) echo "usage: $0 install|finish|tools" >&2; exit 2 ;;
esac
