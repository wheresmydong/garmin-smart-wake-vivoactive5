#!/usr/bin/env bash
set -euo pipefail

# Build a Connect IQ project for Garmin vivoactive 5.
# Usage: ./scripts/build.sh [probe|app] [--sim]

TARGET="${1:-probe}"
RUN_SIM="${2:-}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK_BASE="$HOME/Library/Application Support/Garmin/ConnectIQ"
KEY_FILE="$HOME/.garmin-dev/developer_key.der"

if [ ! -f "$KEY_FILE" ]; then
  echo "ERROR: Missing developer key at $KEY_FILE" >&2
  exit 1
fi

SDK_BIN=""
if [ -f "$SDK_BASE/current-sdk.cfg" ]; then
  SDK_DIR="$(tr -d '\r\n' < "$SDK_BASE/current-sdk.cfg")"
  if [ -x "$SDK_DIR/bin/monkeyc" ]; then
    SDK_BIN="$SDK_DIR/bin"
  fi
fi

if [ -z "$SDK_BIN" ] && [ -d "$SDK_BASE/Sdks" ]; then
  LATEST_SDK="$(ls -1d "$SDK_BASE/Sdks"/connectiq-sdk-* 2>/dev/null | sort -V | tail -n 1 || true)"
  if [ -n "$LATEST_SDK" ] && [ -x "$LATEST_SDK/bin/monkeyc" ]; then
    SDK_BIN="$LATEST_SDK/bin"
  fi
fi

if [ -z "$SDK_BIN" ]; then
  echo "ERROR: Connect IQ SDK not found in $SDK_BASE" >&2
  echo "Open /Applications/SdkManager.app, sign in, and download the latest SDK + vivoactive5 device." >&2
  exit 1
fi

if [ ! -d "$SDK_BASE/Devices/vivoactive5" ]; then
  echo "ERROR: vivoactive5 device profile not found in $SDK_BASE/Devices/" >&2
  echo "Open /Applications/SdkManager.app -> Devices tab -> download 'vívoactive 5'." >&2
  exit 1
fi

case "$TARGET" in
  probe)
    JUNGLE="$ROOT/probe/monkey.jungle"
    OUT="$ROOT/builds/SmartWakeProbe.prg"
    ;;
  app)
    JUNGLE="$ROOT/app/monkey.jungle"
    OUT="$ROOT/builds/SmartWake.prg"
    ;;
  *)
    echo "Usage: $0 [probe|app] [--sim]" >&2
    exit 1
    ;;
esac

mkdir -p "$ROOT/builds"
echo "Using SDK: $SDK_BIN"
echo "Building $TARGET -> $OUT"

"$SDK_BIN/monkeyc" \
  -d vivoactive5 \
  -f "$JUNGLE" \
  -o "$OUT" \
  -y "$KEY_FILE" \
  -l 2 \
  -w

echo "SUCCESS: $OUT ($(du -h "$OUT" | awk '{print $1}'))"

if [ "$RUN_SIM" = "--sim" ]; then
  open -a "$SDK_BIN/ConnectIQ.app"
  sleep 2
  "$SDK_BIN/monkeydo" "$OUT" vivoactive5
fi
