# DPVR G1 — persistent home Wi-Fi + thermal governor

Keeps a DPVR G1 on your home network instead of the stock 30-second
"Album Transfer" access point, and throttles the SoC before it overheats.

The device scripts and prebuilt binaries come from a working lab setup on one
DPVR G1 running firmware **A03 / sdnand**. The packaged installer has been
mock-tested and the discovery helper checked against the live device; a full
end-to-end install from this repo has not yet been run on hardware.

It does not flash, change `aglink_mode`, or touch the bootloader.

## Why the stock AP dies

In mode 2 the media app (`ai_glass_download`) only sends the AGLINK media
keepalive while an HTTP download is active. A small request finishes in
milliseconds, so after ~30 s idle the E907/BT MCU sends
`AG_AD_DOWNLOAD_STOP` (type `0x0e`); the app then syncs and asks the MCU to
cut V821 power. The AP also disappears when no station is associated.

`aglink_keep` sends the same `AG_VD_GENERIC_RESPONSE` (`0x15`, `{0x02, 0x08}`)
frame over the kernel AGLINK Netlink channel (protocol 29) every 2 s, so the
MCU keeps the SoC powered. `sta_home.sh` then replaces the AP with a normal
station link to your router and watches it.

## What gets installed

| Repo file | Device path | Role |
|---|---|---|
| `device/ap_keep.sh` | `/mnt/UDISK/ap_keep.sh` | Mode-2 supervisor: starts the keepalive and the STA watchdog, respawns a spinning `adbd`, enforces the thermal policy. |
| `device/sta_home.sh` | `/mnt/UDISK/sta_home.sh` | Joins home Wi-Fi, applies DHCP and the power-save fix, re-joins when the link drops, falls back to a backup AP after repeated failures. |
| `device/S97apkeep` | `/etc/init.d/S97apkeep` | Boot launcher for the supervisor (runs on every mode-2 boot). |
| `prebuilt/aglink_keep` | `/mnt/UDISK/aglink_keep` | Static RV32 ELF; sends the AGLINK keepalive every 2 s. |
| `prebuilt/aglink_poweroff` | `/mnt/UDISK/aglink_poweroff` | Static RV32 ELF; syncs and sends `AG_VD_POWER_OFF` (`0x05`) for the 83 °C shutdown. |
| generated | `/mnt/UDISK/ap_backup.conf` | WPA2 AP used if home Wi-Fi cannot be reached. |
| generated | `/etc/wifi/wpa_supplicant/wpa_supplicant.conf` | Home network credentials (the previous file is kept at `/mnt/UDISK/wpa_supplicant.conf.orig`). |

The install writes to `/mnt/UDISK` (ext4, writable), one ~400-byte file in
`/etc/init.d`, and `/etc/wifi/wpa_supplicant/wpa_supplicant.conf` (the old
file is kept as a backup). `/etc` is jffs2 and small.

## Requirements

- A DPVR G1 with adb reachable once. The stock AP advertises
  `DPVR G1_<id>`, PSK `123456789`, at `192.168.31.1:5555`, but any working adb
  path is fine (including a USB data cable, untested here).
- macOS (tested) or Linux with `bash`, `adb`, `python3`, and an `arp`
  command. `install.sh` uses Python for a temporary AP keepalive;
  `find_device.sh` uses it for the LAN scan.
- A 2.4 GHz WPA2-PSK network. The glasses' radio is 2.4 GHz only; 5 GHz,
  WPA3, and enterprise authentication are not supported.
- The glasses awake in mode 2 (phone app Album Transfer, or `dpvrctl transfer`).

## Install

1. Join the glasses' AP (phone app Album Transfer first), then:

   ```sh
   adb -P 5070 connect 192.168.31.1:5555
   ```

2. From this repo:

   ```sh
   ./install.sh --ssid "YourHomeWiFi" --psk "your-passphrase"
   ```

   Omit `--ssid`/`--psk` to be prompted. The AP SSID is detected from the
   running AP; override it with `--ap-ssid` if needed. The fallback AP
   passphrase defaults to `123456789` (`--ap-psk` to change).

3. The glasses leave the AP as soon as the supervisor starts. Reconnect this
   Mac to your home Wi-Fi, then:

   ```sh
   ./find_device.sh
   ```

4. You should see `adb ... shell` work at the glasses' home IP. The install
   also wrote `.device.env` (gitignored) with the glasses' `wlan0` MAC, which
   `find_device.sh` uses to avoid connecting to the wrong host.

The previous Wi-Fi config is copied to `/mnt/UDISK/wpa_supplicant.conf.orig`
before it is replaced, and the boot hook is installed last. If an install is
interrupted, no supervisor starts; restore the old config over adb with
`cp /mnt/UDISK/wpa_supplicant.conf.orig /etc/wifi/wpa_supplicant/wpa_supplicant.conf`.

Add `--no-start` to install without starting the supervisor; start it later
with `/etc/init.d/S97apkeep start` over adb.

## Thermal policy

The kernel has no `cpufreq` or cooling devices, so the supervisor drives the
`a27l2` clock through `/sys/kernel/debug/ccudbg` and caps Wi-Fi TX power.
Checks run every 5 s on `thermal_zone0`:

| Stage | Enter | Action | Leave |
|---|---|---|---|
| 0 | boot | 600 MHz, 12 dBm | — |
| 1 | ≥ 68 °C | 360 MHz, 8 dBm | < 62 °C |
| 2 | ≥ 74 °C | 240 MHz, 6 dBm, power save on | < 68 °C → stage 1 |
| 3 | ≥ 83 °C twice (10 s) | tear down Wi-Fi, sync, `aglink_poweroff` | device powers off |

Stage 3 runs `reboot` if the power-off helper is missing or exits non-zero
(a failed `sendto` inside the helper is not detected), so a broken helper does
not leave the device with Wi-Fi down and no supervisor.

This is a tiny headless device; the 68 °C step is deliberately early. In
field testing on the charger, station mode held around 72–73 °C under
sustained load (stage 1).

## Day-to-day

```sh
./find_device.sh                       # locate + adb connect over home Wi-Fi
adb -P 5070 -s <ip>:5555 shell         # shell

# logs (persist across reboots)
adb -P 5070 -s <ip>:5555 shell 'cat /mnt/UDISK/ap_keep.log /mnt/UDISK/sta_home.log'
```

Controls (touch a flag file on the glasses):

| Flag | Effect |
|---|---|
| `/mnt/UDISK/sta_home.off` | Leave home Wi-Fi and raise the backup AP (`192.168.31.1`). Useful for adb recovery; **not** a full phone-app AP (see limitations). |
| `/mnt/UDISK/ap_keep.off` | Stop the supervisor and keepalive. Station mode keeps running until the next reboot; stock 30 s power-off behavior returns on the next mode-2 boot. |

To go back to home Wi-Fi after `sta_home.off`, remove the flag and restart the
supervisor:

```sh
adb -P 5070 -s 192.168.31.1:5555 shell \
  'rm -f /mnt/UDISK/sta_home.off; /etc/init.d/S97apkeep stop; /etc/init.d/S97apkeep start'
```

Uninstall:

```sh
./uninstall.sh
```

This stops the supervisor, removes the init script and binaries, and restores
the original `wpa_supplicant.conf` if a backup exists. The glasses return to
stock behavior (AP that powers off after ~30 s idle).

### If it falls back to the AP

When home Wi-Fi cannot be reached, the glasses raise the backup AP
(`DPVR G1_<id>`, PSK `123456789` unless you changed it). Recover over that AP:

```sh
adb -P 5070 connect 192.168.31.1:5555
adb -P 5070 -s 192.168.31.1:5555 shell \
  'rm -f /mnt/UDISK/sta_home.off; /etc/init.d/S97apkeep stop; sleep 1; /etc/init.d/S97apkeep start'
```

The fallback AP is network-only. For phone-app Album Transfer, power-cycle the
glasses and start a fresh transfer instead.

## Limitations

- **No BLE wake.** This package starts once the glasses are in mode 2. After a
  power-off, use the phone app's Album Transfer (or `dpvrctl`) to wake them;
  the keepalive keeps them running, it does not power them on.
- **Fallback AP is network-only.** `sta_home.sh` stops `ai_glass_download`
  before switching to station mode, and the fallback AP raises only
  `hostapd` + `dnsmasq`. There is no `:80` media server and no AGLINK control
  socket, so the phone app's Album Transfer will not work over it. A fresh
  mode-2 boot from the phone app is needed for that.
- **Phone-app features that need the media app stop working while on home
  Wi-Fi.** That is the trade for a persistent network link.
- **One unit, one firmware.** Clock control uses `ccudbg` debugfs names from
  A03; other firmware may differ. The script degrades quietly if the path is
  absent, but the thermal guarantee is then weaker.
- **adb over TCP is reachable from the LAN.** There is no transport encryption.
  Keep the glasses on a trusted network.
- **No camera/livestream support.** This repo is only the network + thermal
  slice.

## Rebuilding the binaries

The two ELF files are prebuilt so the repo works without a toolchain. To
rebuild with Homebrew LLVM:

```sh
brew install llvm
src/build.py
```

`build.py` compiles `-march=rv32imac -mno-relax -nostdlib` and refuses to emit
a binary with relocations or unexpected sections.
