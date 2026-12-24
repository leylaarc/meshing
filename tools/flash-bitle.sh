#!/bin/bash
# Flash Bitle onto a Seeed XIAO ESP32-S3 + Wio-SX1262 (915 MHz) node.
#
# Buy, per node, before running this:
#   Seeed XIAO ESP32S3 & Wio-SX1262 kit with case and SMA antenna, 915 MHz
#   https://www.seeedstudio.com/XIAO-ESP32S3-for-Meshtastic-LoRa-with-3D-Printed-Enclosure-p-6314.html
#   One USB-C data cable. A USB power bank for the outdoor test.
# Two kits are the trunk test. The kit ships with Meshtastic; this script erases that.
#
# Usage:
#   tools/flash-bitle.sh              # build only
#   tools/flash-bitle.sh /dev/cu.usbmodem101

set -euo pipefail

PORT="${1:-}"
ROOT="${BITLE_SRC:-$HOME/bitle}"
IDF="${IDF_PATH:-$HOME/esp/esp-idf}"
KEYS="$HOME/bitle-keys"

if [[ ! -d "$ROOT/.git" ]]; then
  git clone --depth 1 https://github.com/bitleproject/bitle.git "$ROOT"
fi

if [[ ! -x "$IDF/install.sh" && ! -f "$IDF/export.sh" ]]; then
  mkdir -p "$(dirname "$IDF")"
  git clone --depth 1 --branch v6.0 --recursive https://github.com/espressif/esp-idf.git "$IDF"
fi

if [[ ! -f "$IDF/export.sh" ]]; then
  echo "ESP-IDF export.sh is missing at $IDF" >&2
  exit 1
fi

# shellcheck disable=SC1091
source "$IDF/export.sh"

if [[ ! -d "$IDF/components/esptool_py" && ! -x "$IDF/tools/idf.py" ]]; then
  "$IDF/install.sh" esp32s3
  # shellcheck disable=SC1091
  source "$IDF/export.sh"
fi

if [[ ! -f "$KEYS/bitle_owner_key.hex" ]]; then
  mkdir -p "$KEYS"
  (cd "$ROOT" && python3 tools/gen_owner_key.py)
fi

cd "$ROOT"
idf.py set-target esp32s3
idf.py build

if [[ -n "$PORT" ]]; then
  idf.py -p "$PORT" erase-flash
  idf.py -p "$PORT" flash monitor
else
  echo "Build is ready. Plug in a node and run: tools/flash-bitle.sh /dev/cu.usbmodemXXXX"
fi
