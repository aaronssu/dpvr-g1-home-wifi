#!/usr/bin/env bash
# find_device.sh - locate the glasses on the home LAN and connect adb.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ADB_PORT="${ADB_PORT:-5070}"
MAC=""
FORCE_IP=""
HINT_IP=""

die() { echo "error: $*" >&2; exit 2; }

usage() {
  cat <<'EOF'
usage: ./find_device.sh [options]

  --ip ADDRESS     use this address only (no scan)
  --mac MAC        expected wlan0 MAC (default: .device.env)
  -h, --help       this help

A cached address from .device.env is tried first and discarded if it does not
answer. Scanning the local /24 requires a known MAC (from .device.env or
--mac); --ip uses that address only. ADB_PORT overrides the adb server port
(default 5070).
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --ip) [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--ip needs a value"; FORCE_IP="$2"; shift 2 ;;
    --mac) [ $# -ge 2 ] && [ -n "${2:-}" ] || die "--mac needs a value"; MAC="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

if [ -f "$ROOT/.device.env" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/.device.env"
  MAC="${MAC:-${DEVICE_MAC:-}}"
  HINT_IP="${DEVICE_IP:-}"
fi

if [ -z "$FORCE_IP" ] && [ -z "$MAC" ] && [ -z "$HINT_IP" ]; then
  echo "error: no known device MAC. Run install.sh first (it writes .device.env)," >&2
  echo "       or pass --ip ADDRESS / --mac MAC." >&2
  exit 1
fi

command -v adb >/dev/null 2>&1 || { echo "error: adb not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "error: python3 not found" >&2; exit 1; }

# Print the IP if TCP 5555 answers and (when a MAC is known) the ARP entry
# matches. A single TCP connect also populates the ARP cache.
probe_ip() {
  python3 - "$1" "${MAC:-}" <<'PY'
import re, socket, subprocess, sys

ip, want = sys.argv[1], sys.argv[2].strip().lower()

def norm(mac):
    parts = mac.strip().lower().split(":")
    if len(parts) != 6:
        return ""
    try:
        return ":".join(f"{int(p, 16):02x}" for p in parts)
    except ValueError:
        return ""

s = socket.socket()
s.settimeout(0.7)
try:
    s.connect((ip, 5555))
    s.close()
except Exception:
    sys.exit(1)

if not want:
    print(ip)
    sys.exit(0)

try:
    txt = subprocess.check_output(["arp", "-an"], text=True, timeout=3)
except Exception:
    txt = ""
for line in txt.splitlines():
    m = re.search(r"\((\d+\.\d+\.\d+\.\d+)\)\s+at\s+([0-9a-fA-F:]+)", line)
    if m and m.group(1) == ip and norm(m.group(2)) == want:
        print(ip)
        sys.exit(0)
sys.exit(1)
PY
}

scan_lan() {
  python3 - "$MAC" <<'PY'
import concurrent.futures, re, socket, subprocess, sys

want = sys.argv[1].strip().lower()

def norm(mac):
    parts = mac.strip().lower().split(":")
    if len(parts) != 6:
        return ""
    try:
        return ":".join(f"{int(p, 16):02x}" for p in parts)
    except ValueError:
        return ""

def arp_table():
    out = {}
    try:
        txt = subprocess.check_output(["arp", "-an"], text=True, timeout=3)
        for line in txt.splitlines():
            m = re.search(r"\((\d+\.\d+\.\d+\.\d+)\)\s+at\s+([0-9a-fA-F:]+)", line)
            if m:
                nm = norm(m.group(2))
                if nm:
                    out[m.group(1)] = nm
    except Exception:
        pass
    return out

def prefix():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ".".join(ip.split(".")[:3])
    except Exception:
        return "192.168.1"

def open_5555(host):
    s = socket.socket()
    s.settimeout(0.35)
    try:
        s.connect((host, 5555))
        s.close()
        return host
    except Exception:
        s.close()
        return None

net = prefix()
with concurrent.futures.ThreadPoolExecutor(max_workers=64) as pool:
    hits = [h for h in pool.map(open_5555, (f"{net}.{i}" for i in range(1, 255))) if h]

table = arp_table()
for host in hits:
    if not want or table.get(host) == want:
        print(host)
        sys.exit(0)
sys.exit(1)
PY
}

if [ -n "$FORCE_IP" ]; then
  FOUND="$(probe_ip "$FORCE_IP" || true)"
  [ -n "$FOUND" ] || { echo "no adb on $FORCE_IP:5555 (or MAC mismatch)" >&2; exit 1; }
elif [ -n "$HINT_IP" ] && FOUND="$(probe_ip "$HINT_IP" || true)" && [ -n "$FOUND" ]; then
  :
elif [ -n "$MAC" ]; then
  FOUND="$(scan_lan || true)"
else
  FOUND=""
  echo "Cached address $HINT_IP did not answer and no MAC is known; pass --ip or --mac." >&2
fi

if [ -z "$FOUND" ]; then
  echo "Glasses not found on the local /24 (TCP 5555)." >&2
  echo "Check that this computer is on the home network and the glasses are awake." >&2
  exit 1
fi

echo "Glasses at $FOUND"

adb -P "$ADB_PORT" connect "$FOUND:5555" >/dev/null 2>&1 || true
state=""
for _ in 1 2 3 4 5; do
  state="$(adb -P "$ADB_PORT" -s "$FOUND:5555" get-state 2>/dev/null || true)"
  [ "$state" = "device" ] && break
  sleep 1
done

if [ "$state" != "device" ]; then
  adb -P "$ADB_PORT" disconnect "$FOUND:5555" >/dev/null 2>&1 || true
  adb -P "$ADB_PORT" connect "$FOUND:5555" >/dev/null 2>&1 || true
  state="$(adb -P "$ADB_PORT" -s "$FOUND:5555" get-state 2>/dev/null || true)"
fi
[ "$state" = "device" ] || { echo "adb could not attach to $FOUND:5555 (state: ${state:-none})" >&2; exit 1; }

printf 'DEVICE_MAC=%s\nDEVICE_IP=%s\n' "${MAC}" "$FOUND" >"$ROOT/.device.env"
chmod 600 "$ROOT/.device.env"

echo "adb ready: adb -P $ADB_PORT -s $FOUND:5555 shell"
adb -P "$ADB_PORT" -s "$FOUND:5555" shell \
  'echo "uptime: $(cat /proc/uptime)"; echo "temp0: $(cat /sys/class/thermal/thermal_zone0/temp)"; iw dev wlan0 link 2>/dev/null | grep -E "Connected|signal"' \
  | tr -d '\r' || true
