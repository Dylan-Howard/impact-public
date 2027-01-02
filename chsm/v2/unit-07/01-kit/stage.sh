#!/usr/bin/env bash
# Unit 7 Day 1 staging kit (pipeline/SOURCE-FORMAT.md, "Staging kits").
#   stage.sh             stage /srv/handover/ and the lab helper, then check
#   stage.sh --check     run the preflight only (works offline)
#   stage.sh --teardown  ask for a typed confirmation, then remove what the kit
#                        and the unit created (nothing else)
# Run as: sudo curl -fsSL -o /usr/local/sbin/chsm07-stage <url>/stage.sh && sudo bash /usr/local/sbin/chsm07-stage
# The system SSH service is masked for the unit, so no server starts except through
# chsm07-lab, which refuses anywhere but an isolated link.
set -euo pipefail

KIT="01-kit"
DEST="${KIT_DEST:-/srv/handover}"
BASE_URL="${KIT_BASE_URL:-https://dylan-howard.github.io/impact-public/chsm/v2/unit-07}"
# Each class that shares a Node has a class code, and every name it makes starts
# with it. Teardown looks for all of these and removes only the codes it finds.
CODES=(c1 c2 c3 c4 c5 c6 c7 c8 c9)
HELPER="${KIT_HELPER:-/usr/local/sbin/chsm07-lab}"
STATE="${KIT_STATE:-/var/lib/chsm-unit-07}"
UNITS=(ssh.service ssh.socket)
# Blocked for the unit: a Node that sleeps at the login screen runs no 2:00 AM job.
SLEEPS=(sleep.target suspend.target hibernate.target hybrid-sleep.target)
# The build writes the SHA-256 of the published 01-kit.tar.gz here.
KIT_SHA256="71808b7cc746e00bca9345964f80677bff3722865394a3963c47975a91c09acf"
FILES=("README.txt" "print/vendor-contract.pdf" "print/proofs.pdf" "yearbook/spreads.pdf" "yearbook/print-notes.txt")

fail=0
say() { # status, message
  printf '%s: %s\n' "$1" "$2"
  if [ "$1" = FAIL ]; then fail=1; fi
}

if [ "$(id -u)" -ne 0 ]; then
  echo "FAIL: run this with sudo (sudo bash stage.sh)"
  exit 1
fi

# Stop before anything outside the temporary folder changes.
refuse() { # work folder, reason
  rm -rf "$1"
  echo "FAIL: $2; nothing was changed"
  echo "FAIL: $KIT"
  exit 1
}

stage() {
  local work here src f archive sum
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN
  archive="$work/$KIT.tar.gz"
  # Use the tarball beside this script only when it runs as a file, found by the
  # script's own real path; piped from curl, download it. Never read one from
  # the current directory, which a student may control.
  src="${BASH_SOURCE[0]:-}"
  here=""
  if [ -n "$src" ] && [ -f "$src" ]; then here="$(cd "$(dirname "$(realpath "$src")")" && pwd)"; fi
  if [ -n "$here" ] && [ -f "$here/../$KIT.tar.gz" ]; then
    cp "$here/../$KIT.tar.gz" "$archive" || refuse "$work" "$KIT.tar.gz could not be read"
  else
    curl -fsSL -o "$archive" "$BASE_URL/$KIT.tar.gz" || refuse "$work" "$KIT.tar.gz could not be downloaded"
  fi
  # Check the copy that gets unpacked, before unpacking it.
  sum="$(sha256sum "$archive")" || refuse "$work" "$KIT.tar.gz could not be read"
  if [ "${sum%% *}" != "$KIT_SHA256" ]; then
    refuse "$work" "$KIT.tar.gz does not match the SHA-256 in this script (run the whole staging command again, starting with curl, to get the current script)"
  fi
  tar -xzf "$archive" -C "$work"
  install -d -m 0755 "$DEST"
  for f in "${FILES[@]}"; do
    install -d -m 0755 "$DEST/$(dirname "$f")"
    if ! cmp -s "$work/$KIT/files/$f" "$DEST/$f"; then
      install -m 0644 "$work/$KIT/files/$f" "$DEST/$f"
    fi
  done
  chmod -R a+rX "$DEST"
  install -m 0755 "$work/$KIT/files/chsm07-lab" "$HELPER"
  lock_ssh
  block_sleep
}

installed() { [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ]; }

# Record what was there, then mask the SSH service and keep the package ready to install.
# Masked first: neither an install nor a restart can then start a server by itself.
lock_ssh() {
  local unit
  install -d -m 0755 "$STATE"
  if [ ! -e "$STATE/before" ]; then
    {
      if installed openssh-server; then echo installed; fi
      for unit in "${UNITS[@]}"; do
        if systemctl is-enabled --quiet "$unit" 2>/dev/null; then echo "enabled $unit"; fi
      done
    } > "$STATE/before"
  fi
  for unit in "${UNITS[@]}"; do
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
    mask "$unit"
  done
  if ! installed openssh-server; then
    apt-get -o Acquire::Retries=5 update -qq </dev/null
    DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -y -qq --download-only openssh-server </dev/null >/dev/null
  fi
}

masked() { [ "$(readlink -f "/etc/systemd/system/$1" 2>/dev/null)" = /dev/null ]; }

# The link is what `systemctl mask` makes; made by hand if systemd isn't answering.
mask() { systemctl mask "$1" >/dev/null 2>&1 || { install -d /etc/systemd/system && ln -sfn /dev/null "/etc/systemd/system/$1"; }; }

# The signed-in account's Automatic Suspend setting doesn't cover the login screen, so sleep
# itself is masked. What was masked already is noted first, and left masked by teardown.
block_sleep() {
  local target
  if [ ! -e "$STATE/sleep-before" ]; then
    for target in "${SLEEPS[@]}"; do
      if masked "$target"; then echo "$target"; fi
    done > "$STATE/sleep-before"
  fi
  for target in "${SLEEPS[@]}"; do mask "$target"; done
}

check_ssh() {
  local unit uris
  if [ -x "$HELPER" ]; then say PASS "lab helper staged"; else say FAIL "lab helper staged"; fi
  for unit in "${UNITS[@]}"; do
    if masked "$unit"; then say PASS "$unit is masked"; else say FAIL "$unit is masked (run the staging kit again)"; fi
  done
  if installed openssh-server; then
    say PASS "openssh-server installed"
  elif uris="$(apt-get install -y --print-uris -qq openssh-server </dev/null 2>/dev/null)" && [ -z "$uris" ]; then
    say PASS "openssh-server ready to install offline"
  else
    say FAIL "openssh-server ready to install offline (run the staging kit again, online)"
  fi
  if [[ "$("$HELPER" status 2>/dev/null)" != *running* ]]; then say PASS "no lab SSH server running"; else say FAIL "no lab SSH server running (run: sudo chsm07-lab ssh-stop)"; fi
  if [ "$(grep -c ':ethernet$' <<<"$(nmcli -t -f DEVICE,TYPE device status 2>/dev/null)")" -eq 1 ]; then say PASS "exactly one wired port"; else say FAIL "exactly one wired port"; fi
  for unit in python3 setpriv ip nmcli; do
    if command -v "$unit" >/dev/null 2>&1; then say PASS "$unit found"; else say FAIL "$unit found"; fi
  done
}

check_files() {
  local f
  for f in "${FILES[@]}"; do
    if [ -r "$DEST/$f" ]; then say PASS "$DEST/$f exists"; else say FAIL "$DEST/$f exists"; fi
  done
  if [ -d "$DEST" ] && [ "$(stat -c %a "$DEST")" -ge 755 ]; then
    say PASS "$DEST is readable by every account"
  else
    say FAIL "$DEST is readable by every account"
  fi
}

check_preflight() {
  local id="" version="" user="${SUDO_USER:-}"

  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    id="$(. /etc/os-release && echo "${ID:-}")"
    # shellcheck disable=SC1091
    version="$(. /etc/os-release && echo "${VERSION_ID:-}")"
  fi
  if [ "$id" != ubuntu ]; then
    say FAIL "Ubuntu version: this is not Ubuntu (${id:-unknown})"
  elif [[ "$version" =~ ^[0-9]{2}\.04$ ]] && [ $((10#${version%%.*} % 2)) -eq 0 ]; then
    say PASS "Ubuntu version: $version LTS"
  else
    say FAIL "Ubuntu version: $version is not an LTS release"
  fi

  if [ -z "$user" ] || [ "$user" = root ]; then
    say FAIL "student sudo: run this from a student account with sudo, not as root"
  elif sudo -n -l -U "$user" </dev/null >/dev/null 2>&1 || grep -qw sudo <<<"$(id -nG "$user")"; then
    say PASS "student sudo: $user can use sudo"
  else
    say FAIL "student sudo: $user cannot use sudo"
  fi

  local target awake=0
  for target in "${SLEEPS[@]}"; do
    if ! masked "$target"; then awake=1; say FAIL "$target is masked (run the staging kit again)"; fi
  done
  [ "$awake" -eq 1 ] || say PASS "sleep is blocked"

  # Told, not judged: the checklist turns Wi-Fi off before class and on again afterwards.
  case "$(nmcli radio wifi 2>/dev/null || true)" in
    enabled) echo 'Wi-Fi: on' ;;
    disabled) echo 'Wi-Fi: off' ;;
    *) echo 'Wi-Fi: cannot tell' ;;
  esac
}

summary() {
  if [ "$fail" -eq 0 ]; then echo "PASS: $KIT"; else echo "FAIL: $KIT"; fi
  exit "$fail"
}

# The lab supervisors and servers, found without the helper. A server rewrites its process
# title, so its PID file is read too.
lab_processes() {
  { grep -lsaP -e 'chsm07-lab\x00supervise\x00|sshd[\x00 ]-D[\x00 ]-e[\x00 ]-f[\x00 ]/run/chsm07/' /proc/[0-9]*/cmdline | cut -d/ -f3 || true
    if grep -qsa sshd "/proc/$(cat /run/chsm07/sshd.pid 2>/dev/null || echo none)/cmdline"; then cat /run/chsm07/sshd.pid; fi
  } | sort -u
}

# Stop the lab server, then put the SSH package and service back as they were.
unlock_ssh() {
  local unit
  local p
  if [ -x "$HELPER" ]; then "$HELPER" ssh-stop >/dev/null || true; fi
  # Also without the helper: no server and no lab connection may outlive the kit.
  for p in $(lab_processes); do kill "$p" 2>/dev/null || true; done
  sleep 1
  for p in $(lab_processes); do kill -9 "$p" 2>/dev/null || true; done
  nmcli connection delete chsm07-lab >/dev/null 2>&1 || true
  # Looked at while the server's PID file is still there.
  sleep 1
  if [ -z "$(lab_processes)" ]; then say PASS "no lab server left"; else say FAIL "no lab server left (restart the Node)"; fi
  rm -f "$HELPER" /run/chsm07-stops
  rm -rf /run/chsm07
  [ -e "$STATE/before" ] || return 0
  if ! grep -qx installed "$STATE/before" && installed openssh-server; then
    DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq openssh-server </dev/null >/dev/null
  fi
  for unit in "${UNITS[@]}"; do
    systemctl unmask "$unit" >/dev/null 2>&1 || true
    if masked "$unit"; then rm -f "/etc/systemd/system/$unit"; fi
    if grep -qx "enabled $unit" "$STATE/before"; then systemctl enable "$unit" >/dev/null 2>&1 || true; fi
  done
  if [ -e "$STATE/sleep-before" ]; then
    for unit in "${SLEEPS[@]}"; do
      grep -qx "$unit" "$STATE/sleep-before" && continue
      systemctl unmask "$unit" >/dev/null 2>&1 || true
      if masked "$unit"; then rm -f "/etc/systemd/system/$unit"; fi
    done
  fi
  rm -rf "$STATE"
}

# The codes with anything of the unit's on this Node.
codes_present() {
  local s
  for s in "${CODES[@]}"; do
    if getent passwd "$s-editor" >/dev/null || getent group "$s-yearbook" >/dev/null ||
      [ -e "/srv/$s-yearbook" ] || [ -L "/srv/$s-yearbook" ] ||
      [ -n "$(backups "$s")" ] || crontab -l </dev/null 2>/dev/null | grep -qE "/backup/$s-yearbook-|/srv/$s-yearbook/"; then
      echo "$s"
    fi
  done
}

# One class's nightly archives, named for the day they were made.
backups() {
  find /backup -maxdepth 1 -type f -name "$1-yearbook-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].tgz" 2>/dev/null || true
}

# What the unit creates for one class: the group, the editor user and its
# home, the class folder, the 2:00 AM cron line and the nightly archives.
teardown_section() {
  local s="$1" user group
  user="$s-editor"
  group="$s-yearbook"
  remove_cron "$s"
  local file
  while IFS= read -r file; do [ -z "$file" ] || rm -f -- "$file"; done <<<"$(backups "$s")"
  if [ -d "/srv/$s-yearbook" ] && [ ! -L "/srv/$s-yearbook" ]; then rm -rf "/srv/$s-yearbook"; fi
  if getent passwd "$user" >/dev/null; then
    end_processes "$user"
    userdel -r "$user" 2>/dev/null || userdel "$user" || true
  fi
  if getent group "$group" >/dev/null; then groupdel "$group" || true; fi
}

# userdel refuses while anything still runs as the user, such as a left-over `yes`.
end_processes() {
  local tries
  for tries in 1 2 3 4 5 6; do
    pkill -9 -u "$1" 2>/dev/null || return 0
    sleep 0.5
  done
  echo "Processes of $1 are still running after $tries tries" >&2
}

# Looked at, not assumed.
check_gone() {
  local s names left=()
  if names="$(nmcli -t -f NAME connection show 2>/dev/null)" && ! grep -qx chsm07-lab <<<"$names"; then
    say PASS "no lab connection left"
  else
    say FAIL "no lab connection left (run: sudo nmcli connection delete chsm07-lab)"
  fi
  for s in "${CODES[@]}"; do
    if [ -n "$(backups "$s")" ]; then left+=("archives /backup/$s-yearbook-*.tgz"); fi
    if getent passwd "$s-editor" >/dev/null; then left+=("user $s-editor"); fi
    if getent group "$s-yearbook" >/dev/null; then left+=("group $s-yearbook"); fi
    if [ -e "/srv/$s-yearbook" ]; then left+=("folder /srv/$s-yearbook"); fi
  done
  if [ -e "$DEST" ]; then left+=("folder $DEST"); fi
  if [ "${#left[@]}" -eq 0 ]; then
    say PASS "no lab user, group or folder left"
  else
    say FAIL "no lab user, group or folder left: ${left[*]}"
  fi
}

# Delete only this class's lines from root's crontab.
remove_cron() {
  local s="$1" tmp
  command -v crontab >/dev/null 2>&1 || return 0
  tmp="$(mktemp)"
  if crontab -l </dev/null >"$tmp" 2>/dev/null && grep -qE "/backup/$s-yearbook-|/srv/$s-yearbook/" "$tmp"; then
    grep -vE "/backup/$s-yearbook-|/srv/$s-yearbook/" "$tmp" >"$tmp.new" || true
    if grep -qE '[^[:space:]]' "$tmp.new"; then crontab "$tmp.new"; else crontab -r; fi
    rm -f "$tmp.new"
  fi
  rm -f "$tmp"
}

teardown() {
  local answer="" s
  echo "This stops the lab SSH server, removes the lab helper and restores the SSH service and sleep."
  local codes
  codes="$(codes_present | tr '\n' ' ')"
  codes="${codes% }"
  echo "It also removes $DEST, and for each class code found (${codes:-none}) its <code>-editor user and home,"
  echo "<code>-yearbook group and folder in /srv, 2:00 AM cron line and /backup archives."
  echo "Nothing else is touched. Type 'teardown' to continue:"
  if { : </dev/tty; } 2>/dev/null; then read -r answer </dev/tty; else read -r answer || true; fi
  if [ "$answer" != "teardown" ]; then
    echo "FAIL: teardown not confirmed, nothing removed"
    exit 1
  fi
  unlock_ssh
  rm -rf "$DEST"
  for s in $codes; do teardown_section "$s"; done
  rmdir /backup 2>/dev/null || true
  check_gone
  if [ "$fail" -eq 0 ]; then echo "PASS: $KIT torn down"; else echo "FAIL: $KIT not fully torn down"; fi
  exit "$fail"
}

case "${1:-}" in
  "") stage; check_files; check_ssh; check_preflight; summary ;;
  --check) check_files; check_ssh; check_preflight; summary ;;
  --teardown) teardown ;;
  *) echo "usage: stage.sh [--check|--teardown]"; exit 2 ;;
esac
