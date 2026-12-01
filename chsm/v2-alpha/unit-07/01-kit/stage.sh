#!/usr/bin/env bash
# Unit 7 Day 1 staging kit (pipeline/SOURCE-FORMAT.md, "Staging kits").
#   stage.sh             stage /srv/handover/, then check
#   stage.sh --check     run the preflight only
#   stage.sh --teardown  ask for a typed confirmation, then remove what the kit
#                        and the unit created (nothing else)
# Run as: curl -fsSL <url>/stage.sh | sudo bash   (or sudo bash stage.sh)
set -euo pipefail

KIT="01-kit"
DEST="${KIT_DEST:-/srv/handover}"
BASE_URL="${KIT_BASE_URL:-https://dylan-howard.github.io/impact-public/chsm/v2-alpha/unit-07}"
# Sections that share the Nodes: names carry the section's prefix (p2, p3).
SECTIONS="${KIT_SECTIONS:-p2 p3}"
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

stage() {
  local work here src f
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' RETURN
  # Use the tarball beside this script only when it runs as a file, found by the
  # script's own real path; piped from curl, download it. Never read one from
  # the current directory, which a student may control.
  src="${BASH_SOURCE[0]:-}"
  here=""
  if [ -n "$src" ] && [ -f "$src" ]; then here="$(cd "$(dirname "$(realpath "$src")")" && pwd)"; fi
  if [ -n "$here" ] && [ -f "$here/../$KIT.tar.gz" ]; then
    tar -xzf "$here/../$KIT.tar.gz" -C "$work"
  else
    curl -fsSL "$BASE_URL/$KIT.tar.gz" | tar -xzf - -C "$work"
  fi
  install -d -m 0755 "$DEST"
  for f in "${FILES[@]}"; do
    install -d -m 0755 "$DEST/$(dirname "$f")"
    if ! cmp -s "$work/$KIT/files/$f" "$DEST/$f"; then
      install -m 0644 "$work/$KIT/files/$f" "$DEST/$f"
    fi
  done
  chmod -R a+rX "$DEST"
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
  local id="" version="" user="${SUDO_USER:-}" key value uid bus off=0 read_any=0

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
  elif sudo -n -l -U "$user" </dev/null >/dev/null 2>&1 || id -nG "$user" | tr ' ' '\n' | grep -qx sudo; then
    say PASS "student sudo: $user can use sudo"
  else
    say FAIL "student sudo: $user cannot use sudo"
  fi

  if timeout 120 apt-get update -q </dev/null >/dev/null 2>&1; then
    say PASS "apt internet: package lists downloaded"
  else
    say FAIL "apt internet: apt update failed"
  fi

  if dpkg-query -W -f='${Status}' openssh-server 2>/dev/null | grep -q '^install ok installed'; then
    echo "INFO: openssh-server is already installed"
  else
    echo "INFO: openssh-server is not installed"
  fi

  # Automatic Suspend lives in the signed-in user's desktop settings.
  if [ -n "$user" ] && [ "$user" != root ] && command -v gsettings >/dev/null 2>&1 && uid="$(id -u "$user" 2>/dev/null)"; then
    bus="unix:path=/run/user/$uid/bus"
    for key in sleep-inactive-ac-type sleep-inactive-battery-type; do
      if value="$(sudo -u "$user" env DBUS_SESSION_BUS_ADDRESS="$bus" gsettings get org.gnome.settings-daemon.plugins.power "$key" </dev/null 2>/dev/null)"; then
        read_any=$((read_any + 1))
        if [ "$value" = "'nothing'" ]; then off=$((off + 1)); else say FAIL "Automatic Suspend: $key is $value (set Settings, Power, Automatic Suspend to Off)"; fi
      fi
    done
    if [ "$read_any" -eq 0 ]; then
      echo "SKIP: Automatic Suspend could not be read here; check Settings, Power by hand"
    elif [ "$off" -eq "$read_any" ]; then
      say PASS "Automatic Suspend: off"
    fi
  else
    echo "SKIP: Automatic Suspend could not be read here; check Settings, Power by hand"
  fi
}

summary() {
  if [ "$fail" -eq 0 ]; then echo "PASS: $KIT"; else echo "FAIL: $KIT"; fi
  exit "$fail"
}

# What the unit creates for one section: the group, the editor user and its
# home, the section folder, the 2:00 AM cron line and the nightly archives.
teardown_section() {
  local s="$1" user group
  user="$s-editor"
  group="$s-yearbook"
  remove_cron "$s"
  find /backup -maxdepth 1 -type f -name "$s-yearbook-*.tgz" -delete 2>/dev/null || true
  if [ -d "/srv/$s-yearbook" ] && [ ! -L "/srv/$s-yearbook" ]; then rm -rf "/srv/$s-yearbook"; fi
  if getent passwd "$user" >/dev/null; then userdel -r "$user" 2>/dev/null || userdel "$user"; fi
  if getent group "$group" >/dev/null; then groupdel "$group"; fi
}

# Delete only this section's lines from root's crontab.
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
  echo "This removes $DEST, and for each section ($SECTIONS) its <section>-editor user and home,"
  echo "<section>-yearbook group and folder in /srv, 2:00 AM cron line and /backup archives."
  echo "Nothing else is touched. Type 'teardown' to continue:"
  if { : </dev/tty; } 2>/dev/null; then read -r answer </dev/tty; else read -r answer || true; fi
  if [ "$answer" != "teardown" ]; then
    echo "FAIL: teardown not confirmed, nothing removed"
    exit 1
  fi
  rm -rf "$DEST"
  for s in $SECTIONS; do teardown_section "$s"; done
  rmdir /backup 2>/dev/null || true
  echo "PASS: $KIT torn down"
}

case "${1:-}" in
  "") stage; check_files; check_preflight; summary ;;
  --check) check_files; check_preflight; summary ;;
  --teardown) teardown ;;
  *) echo "usage: stage.sh [--check|--teardown]"; exit 2 ;;
esac
