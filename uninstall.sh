#!/usr/bin/env bash
# uninstall.sh - remove the package and restore the previous Wi-Fi config.
set -euo pipefail

ADB_PORT="${ADB_PORT:-5070}"
SERIAL=""

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<'EOF'
usage: ./uninstall.sh [--serial SERIAL]
ADB_PORT overrides the adb server port (default 5070).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --serial)
      [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--serial needs a value"
      SERIAL="$2"
      shift 2
      ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

command -v adb >/dev/null 2>&1 || die "adb not found in PATH"
ADB=(adb -P "$ADB_PORT")
if [ -n "$SERIAL" ]; then
  A=("${ADB[@]}" -s "$SERIAL")
else
  devices_=$("${ADB[@]}" devices | sed -n 's/^\([^[:space:]]*\)[[:space:]]*device$/\1/p')
  count=$(printf '%s\n' "$devices_" | grep -c . || true)
  [ "$count" = 1 ] || die "expected exactly one adb device, found $count (pass --serial)"
  A=("${ADB[@]}" -s "$devices_")
fi

"${A[@]}" shell '
  /etc/init.d/S97apkeep stop >/dev/null 2>&1 || true
  if [ -f /mnt/UDISK/wpa_supplicant.conf.orig ]; then
    cp /mnt/UDISK/wpa_supplicant.conf.orig /etc/wifi/wpa_supplicant/wpa_supplicant.conf && \
      chmod 600 /etc/wifi/wpa_supplicant/wpa_supplicant.conf && \
      rm -f /mnt/UDISK/wpa_supplicant.conf.orig
  fi
  rm -f /etc/init.d/S97apkeep \
        /mnt/UDISK/ap_keep.sh /mnt/UDISK/sta_home.sh /mnt/UDISK/S97apkeep \
        /mnt/UDISK/aglink_keep /mnt/UDISK/aglink_poweroff \
        /mnt/UDISK/ap_keep.off /mnt/UDISK/sta_home.off /mnt/UDISK/ap_backup.conf
  sync
'

echo "Removed. The glasses return to stock mode-2 behavior on the next boot"
echo "(the AP powers off after ~30 s idle). Logs remain in /mnt/UDISK."
