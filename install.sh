#!/usr/bin/env bash
# install.sh - install the DPVR G1 keepalive + home-Wi-Fi + thermal package.
#
# Run this while adb can reach the glasses (normally joined to their stock AP).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ADB_PORT="${ADB_PORT:-5070}"
SSID=""
PSK=""
AP_SSID=""
AP_PSK=""
SERIAL=""
START=1

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
usage: ./install.sh [options]

  --ssid NAME       home Wi-Fi SSID (prompted if omitted)
  --psk PASS        home Wi-Fi passphrase (prompted if omitted)
  --ap-ssid NAME    fallback AP SSID (default: detect from the running AP)
  --ap-psk PASS     fallback AP passphrase (default: 123456789)
  --serial SERIAL   adb serial (default: the only connected device)
  --no-start        install only; do not start the supervisor
  -h, --help        this help

ADB_PORT overrides the adb server port (default 5070).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --ssid) [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--ssid needs a value"; SSID="$2"; shift 2 ;;
    --psk) [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--psk needs a value"; PSK="$2"; shift 2 ;;
    --ap-ssid) [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--ap-ssid needs a value"; AP_SSID="$2"; shift 2 ;;
    --ap-psk) [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--ap-psk needs a value"; AP_PSK="$2"; shift 2 ;;
    --serial) [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--serial needs a value"; SERIAL="$2"; shift 2 ;;
    --no-start) START=0; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

command -v adb >/dev/null 2>&1 || die "adb not found in PATH"

TMP=""
KEEPALIVE_PID=""
cleanup() {
  [ -n "$KEEPALIVE_PID" ] && kill "$KEEPALIVE_PID" 2>/dev/null
  [ -n "$TMP" ] && rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# The stock mode-2 AP powers off after ~30 s without HTTP traffic, which can
# happen while the user is typing credentials. Keep a 0-byte TCP:80 cycle
# going for the whole install; it is harmless when the AP is not present.
AP_HOST="${AP_HOST:-192.168.31.1}"
if command -v python3 >/dev/null 2>&1; then
  python3 -c '
import socket, sys, time
host = sys.argv[1]
while True:
    try:
        s = socket.create_connection((host, 80), timeout=2)
        time.sleep(4)
        s.close()
    except Exception:
        time.sleep(0.5)
' "$AP_HOST" &
  KEEPALIVE_PID=$!
fi

ADB=(adb -P "$ADB_PORT")
if [ -n "$SERIAL" ]; then
  DEV_LABEL="$SERIAL"
  A=("${ADB[@]}" -s "$SERIAL")
else
  devices_=$("${ADB[@]}" devices | sed -n 's/^\([^[:space:]]*\)[[:space:]]*device$/\1/p')
  count=$(printf '%s\n' "$devices_" | grep -c . || true)
  [ "$count" = 1 ] || die "expected exactly one adb device, found $count. Connect the glasses and pass --serial <serial> if needed."
  DEV_LABEL="$devices_"
  A=("${ADB[@]}" -s "$devices_")
fi

state=$("${A[@]}" get-state 2>/dev/null || true)
[ "$state" = "device" ] || die "adb device is not ready (state: ${state:-none})"

mode=$("${A[@]}" shell 'cat /sys/kernel/aglink_mode' | tr -d '\r')
[ "$mode" = "2" ] || die "glasses are in mode ${mode:-unknown}, not mode 2. Start Album Transfer (or dpvrctl transfer), then retry."

if [ -z "$SSID" ]; then
  read -r -p "Home Wi-Fi SSID: " SSID
fi
if [ -z "$PSK" ]; then
  read -r -s -p "Home Wi-Fi passphrase: " PSK
  echo
fi
[ -n "$SSID" ] || die "home SSID is required"
case "$SSID" in *$'\n'*) die "SSID must be one line" ;; esac
case "$SSID" in *'"'*) die "SSID must not contain a double quote" ;; esac
case "$SSID" in *\\*) die "SSID must not contain a backslash" ;; esac
ssid_bytes=$(printf '%s' "$SSID" | LC_ALL=C wc -c | tr -d ' ')
[ "$ssid_bytes" -le 32 ] || die "SSID must be at most 32 bytes"
case "$PSK" in *'"'*) die "passphrase must not contain a double quote" ;; esac
case "$PSK" in *\\*) die "passphrase must not contain a backslash" ;; esac
case "$PSK" in *$'\n'*) die "passphrase must be one line" ;; esac
psk_bytes=$(printf '%s' "$PSK" | LC_ALL=C wc -c | tr -d ' ')
case "$PSK" in
  *[!0-9a-fA-F]*) is_hex=0 ;;
  *) is_hex=1 ;;
esac
PSK_HEX=0
if [ "$psk_bytes" -eq 64 ] && [ "$is_hex" = 1 ]; then
  PSK_HEX=1
else
  { [ "$psk_bytes" -ge 8 ] && [ "$psk_bytes" -le 63 ]; } || die "WPA passphrase must be 8-63 bytes (or 64 hex digits)"
fi

# Fallback AP details: prefer what is already installed, else read the live AP.
if [ -z "$AP_SSID" ]; then
  AP_SSID=$("${A[@]}" shell "sed -n 's/^ssid=//p' /mnt/UDISK/ap_backup.conf 2>/dev/null" | tr -d '\r' | sed -n 1p)
fi
if [ -z "$AP_SSID" ]; then
  if "${A[@]}" shell 'iw dev wlan0 info 2>/dev/null | grep -q "type AP"'; then
    AP_SSID=$("${A[@]}" shell "iw dev wlan0 info 2>/dev/null | sed -n 's/^[[:space:]]*ssid //p'" | tr -d '\r' | sed -n 1p)
  fi
fi
[ -n "$AP_SSID" ] || die "could not detect the fallback AP SSID; pass --ap-ssid \"DPVR G1_...\""
if [ -z "$AP_PSK" ]; then
  AP_PSK=$("${A[@]}" shell "sed -n 's/^wpa_passphrase=//p' /mnt/UDISK/ap_backup.conf 2>/dev/null" | tr -d '\r' | sed -n 1p)
fi
[ -n "$AP_PSK" ] || AP_PSK="123456789"
case "$AP_SSID" in *$'\n'*|*$'\r'*) die "fallback AP SSID must be one line" ;; esac
case "$AP_PSK" in *$'\n'*|*$'\r'*) die "fallback AP passphrase must be one line" ;; esac
ap_ssid_bytes=$(printf '%s' "$AP_SSID" | LC_ALL=C wc -c | tr -d ' ')
[ "$ap_ssid_bytes" -le 32 ] || die "fallback AP SSID must be at most 32 bytes"
ap_psk_bytes=$(printf '%s' "$AP_PSK" | LC_ALL=C wc -c | tr -d ' ')
{ [ "$ap_psk_bytes" -ge 8 ] && [ "$ap_psk_bytes" -le 63 ]; } || die "fallback AP passphrase must be 8-63 bytes"

MAC=$("${A[@]}" shell 'cat /sys/class/net/wlan0/address' | tr -d '\r')
[ -n "$MAC" ] || die "could not read wlan0 MAC"

for f in prebuilt/aglink_keep prebuilt/aglink_poweroff device/ap_keep.sh device/sta_home.sh device/S97apkeep; do
  [ -f "$ROOT/$f" ] || die "missing $f"
done

TMP="$(mktemp -d)"
umask 077

{
  printf 'ctrl_interface=/etc/wifi/wpa_supplicant/sockets\n'
  printf 'disable_scan_offload=1\n'
  printf 'update_config=1\n'
  printf 'wowlan_triggers=any\n\n'
  printf 'network={\n'
  printf '\tssid="%s"\n' "$SSID"
  printf '\tscan_ssid=1\n'
  if [ "$PSK_HEX" = 1 ]; then
    printf '\tpsk=%s\n' "$PSK"
  else
    printf '\tpsk="%s"\n' "$PSK"
  fi
  printf '\tproto=RSN\n'
  printf '\tkey_mgmt=WPA-PSK\n'
  printf '\tpriority=1\n'
  printf '\tvht=1\n'
  printf '}\n'
} >"$TMP/wpa_supplicant.conf"

{
  printf 'interface=wlan0\n'
  printf 'driver=nl80211\n'
  printf 'ssid=%s\n' "$AP_SSID"
  printf 'hw_mode=g\n'
  printf 'channel=9\n'
  printf 'ieee80211n=1\n'
  printf 'wpa=2\n'
  printf 'wpa_passphrase=%s\n' "$AP_PSK"
  printf 'wpa_key_mgmt=WPA-PSK\n'
  printf 'rsn_pairwise=CCMP\n'
} >"$TMP/ap_backup.conf"

echo "Installing on $DEV_LABEL (wlan0 $MAC)"

"${A[@]}" push "$ROOT/prebuilt/aglink_keep" /mnt/UDISK/aglink_keep >/dev/null
"${A[@]}" push "$ROOT/prebuilt/aglink_poweroff" /mnt/UDISK/aglink_poweroff >/dev/null
"${A[@]}" push "$ROOT/device/ap_keep.sh" /mnt/UDISK/ap_keep.sh >/dev/null
"${A[@]}" push "$ROOT/device/sta_home.sh" /mnt/UDISK/sta_home.sh >/dev/null
"${A[@]}" push "$ROOT/device/S97apkeep" /mnt/UDISK/S97apkeep >/dev/null
# Write the credentials under umask 077: adb push would create them 0644 and a
# failure between the push and a later chmod would leave the PSK readable.
"${A[@]}" shell 'umask 077; cat > /mnt/UDISK/wpa_supplicant.conf.new' \
  <"$TMP/wpa_supplicant.conf" || die "could not write wpa_supplicant.conf.new"
"${A[@]}" shell 'umask 077; cat > /mnt/UDISK/ap_backup.conf' \
  <"$TMP/ap_backup.conf" || die "could not write ap_backup.conf"

"${A[@]}" shell '
  set -e
  umask 077
  [ -f /mnt/UDISK/wpa_supplicant.conf.orig ] || \
    cat /etc/wifi/wpa_supplicant/wpa_supplicant.conf > /mnt/UDISK/wpa_supplicant.conf.orig
  chmod 600 /mnt/UDISK/wpa_supplicant.conf.orig
  chmod 755 /mnt/UDISK/aglink_keep /mnt/UDISK/aglink_poweroff \
    /mnt/UDISK/ap_keep.sh /mnt/UDISK/sta_home.sh /mnt/UDISK/S97apkeep
  rm -f /mnt/UDISK/ap_keep.off /mnt/UDISK/sta_home.off
  chmod 600 /etc/wifi/wpa_supplicant/wpa_supplicant.conf
  cat /mnt/UDISK/wpa_supplicant.conf.new > /etc/wifi/wpa_supplicant/wpa_supplicant.conf
  rm -f /mnt/UDISK/wpa_supplicant.conf.new
  cp /mnt/UDISK/S97apkeep /etc/init.d/S97apkeep
  chmod 755 /etc/init.d/S97apkeep
  sync
'

printf 'DEVICE_MAC=%s\nHOME_SSID=%q\n' "$MAC" "$SSID" >"$ROOT/.device.env"
chmod 600 "$ROOT/.device.env"

if [ "$START" = 1 ]; then
  echo "Starting the supervisor; the glasses will leave the AP now."
  "${A[@]}" shell '/etc/init.d/S97apkeep stop >/dev/null 2>&1 || true; /etc/init.d/S97apkeep start' >/dev/null 2>&1 || true
fi

echo
echo "Installed."
echo "  home network : $SSID"
echo "  fallback AP  : $AP_SSID (PSK as configured; default 123456789)"
echo "  device MAC   : $MAC"
if [ "$START" = 1 ]; then
  echo
  echo "Reconnect this computer to \"$SSID\", then run: ./find_device.sh"
else
  echo
  echo "Start it with: adb -P $ADB_PORT shell '/etc/init.d/S97apkeep start'"
fi
