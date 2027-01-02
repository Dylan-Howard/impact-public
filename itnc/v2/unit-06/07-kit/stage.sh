#!/usr/bin/env bash
set -euo pipefail
set -E
KIT="07-kit"
HELPER=/usr/local/sbin/itnc06-d7
PACKAGES="dnsmasq-base bind9-dnsutils iputils-ping"
BASE_URL="${KIT_BASE_URL:-https://dylan-howard.github.io/impact-public/itnc/v2/unit-06}"
STATE=/var/lib/itnc-unit-06
fail=0
trap 'echo "FAIL: command failed"; echo "FAIL: $KIT"; exit 1' ERR
say_check() {
  printf '%s: %s\n' "$2" "$1"
  if [ "$2" = FAIL ]; then fail=1; fi
}
summary() {
  if [ "$fail" -eq 0 ]; then echo "PASS: $KIT"; else echo "FAIL: $KIT"; fi
  exit "$fail"
}
fetch() {
  local src here=""
  src="${BASH_SOURCE[0]:-}"
  if [ -n "$src" ] && [ -f "$src" ]; then here="$(cd "$(dirname "$(realpath "$src")")" && pwd)"; fi
  if [ -n "$here" ] && [ -f "$here/../$KIT.tar.gz" ]; then
    tar -xzf "$here/../$KIT.tar.gz" -C "$work"
  else
    curl -fsSL --retry 3 "$BASE_URL/$KIT.tar.gz" | tar -xzf - -C "$work"
  fi
}
installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q '^install ok installed$'; }
confirm() {
  local answer=""
  echo "Type teardown to remove the Unit 6 Day 7 staging:"
  if { : </dev/tty; } 2>/dev/null; then read -r answer </dev/tty; else read -r answer || true; fi
  if [ "$answer" != teardown ]; then say_check 'teardown confirmation' FAIL; summary; fi
}
if [ "$(id -u)" -ne 0 ]; then say_check 'run with sudo' FAIL; summary; fi

stage() {
  local pkg missing=""
  fetch
  for pkg in $PACKAGES; do
    if ! installed "$pkg"; then missing="$missing $pkg"; fi
  done
  install -d -m 0755 "$STATE"
  if [ -n "$missing" ]; then
    # Recorded before the install, so an interrupted one can still be undone.
    for pkg in $missing; do echo "$pkg" >> "$STATE/packages"; done
    apt-get -o Acquire::Retries=5 update -qq
    # shellcheck disable=SC2086
    DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -y --no-install-recommends $missing
  fi
  install -m 0755 "$work/$KIT/files/itnc06-d7" "$HELPER"
  : > "$STATE/$KIT"
}
# The lab servers the Unit 6 helpers started, and the supervisors that start them.
lab_processes() { grep -lsaP -e 'itnc06-d[478]\x00supervise\x00|\x00--pid-file=/run/itnc06' /proc/[0-9]*/cmdline | cut -d/ -f3 || true; }
wired_ports() { nmcli -t -f DEVICE,TYPE device status 2>/dev/null | awk -F: '$2 == "ethernet" {print $1}'; }
check() {
  local pkg tool
  if [ -x "$HELPER" ]; then say_check 'lab helper staged' PASS; else say_check 'lab helper staged' FAIL; fi
  for pkg in $PACKAGES; do
    if installed "$pkg"; then say_check "$pkg installed" PASS; else say_check "$pkg installed" FAIL; fi
  done
  if command -v nmcli >/dev/null 2>&1 && nmcli general status >/dev/null 2>&1; then say_check 'NetworkManager answers' PASS; else say_check 'NetworkManager answers' FAIL; fi
  if [ "$(wired_ports | grep -c .)" -eq 1 ]; then say_check 'exactly one wired port' PASS; else say_check 'exactly one wired port' FAIL; fi
  # Told, not judged: the checklist turns Wi-Fi off first and back on last.
  case "$(nmcli radio wifi 2>/dev/null || true)" in
    enabled) echo 'Wi-Fi: on' ;;
    disabled) echo 'Wi-Fi: off' ;;
    *) echo 'Wi-Fi: cannot tell' ;;
  esac
  # The helper refuses to serve without these.
  for tool in ip python3 setpriv; do
    if command -v "$tool" >/dev/null 2>&1; then say_check "$tool found" PASS; else say_check "$tool found" FAIL; fi
  done
  if command -v resolvectl >/dev/null 2>&1 && systemctl is-active --quiet systemd-resolved; then say_check 'systemd-resolved answers lookups' PASS; else say_check 'systemd-resolved answers lookups' FAIL; fi
  if command -v nano >/dev/null 2>&1; then say_check 'nano editor found' PASS; else say_check 'nano editor found' FAIL; fi
  if systemctl is-active --quiet dnsmasq; then say_check 'no system dnsmasq service running' FAIL; else say_check 'no system dnsmasq service running' PASS; fi
  if nmcli -t -f NAME connection show 2>/dev/null | grep -qx 'itnc06-lab'; then say_check 'no lab connection left over (run: sudo itnc06-d7 reset)' FAIL; else say_check 'no lab connection left over' PASS; fi
  if [ -z "$(lab_processes)" ]; then say_check 'no lab server running' PASS; else say_check 'no lab server running (run: sudo itnc06-d7 reset)' FAIL; fi
  if [ ! -e /etc/itnc06 ]; then say_check 'no lab files left' PASS; else say_check 'no lab files left (run: sudo itnc06-d7 reset)' FAIL; fi
}
teardown() {
  local p names
  if [ -x "$HELPER" ]; then "$HELPER" reset >/dev/null || true; fi
  # Also without the helper: no server and no lab connection may outlive the kit.
  for p in $(lab_processes); do kill "$p" 2>/dev/null || true; done
  sleep 1
  for p in $(lab_processes); do kill -9 "$p" 2>/dev/null || true; done
  if command -v nmcli >/dev/null 2>&1; then nmcli connection delete itnc06-lab >/dev/null 2>&1 || true; fi
  rm -rf /etc/itnc06 /run/itnc06-dnsmasq.pid /run/itnc06-dnsmasq.err /run/itnc06-status /run/itnc06-settled /run/itnc06-stops /run/itnc06.leases /run/itnc06-zone.*.conf
  rm -f "$HELPER" "$STATE/$KIT"
  if ! compgen -G "$STATE/*-kit" >/dev/null && [ -f "$STATE/packages" ]; then
    sort -u "$STATE/packages" | xargs -r apt-get purge -y
    rm -f "$STATE/packages"
  fi
  rmdir --ignore-fail-on-non-empty "$STATE" 2>/dev/null || true
  say_check 'Day 7 lab files removed' PASS
  # Looked at, not assumed.
  sleep 1
  if [ -z "$(lab_processes)" ]; then say_check 'no lab server left' PASS; else say_check 'no lab server left (restart the Node)' FAIL; fi
  if names="$(nmcli -t -f NAME connection show 2>/dev/null)" && ! grep -qx 'itnc06-lab' <<< "$names"; then
    say_check 'no lab connection left' PASS
  else
    say_check 'no lab connection left (run: sudo nmcli connection delete itnc06-lab)' FAIL
  fi
}

if [ "$#" -gt 1 ]; then say_check 'usage: stage.sh [--check|--teardown]' FAIL; summary; fi

case "${1:-}" in
  '')
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    stage
    check
    summary
    ;;
  --check) check; summary ;;
  --teardown) confirm; teardown; summary ;;
  *) say_check 'usage: stage.sh [--check|--teardown]' FAIL; summary ;;
esac
