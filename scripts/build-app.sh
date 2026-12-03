#!/usr/bin/env bash
# Builds build/Aura Scanner.app from the SwiftPM package and ad-hoc signs it.
# Usage: scripts/build-app.sh [run] [app arguments...]   (e.g. scripts/build-app.sh run --camera C922)
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Aura Scanner.app"
BUILD_LOG="$(mktemp)"
if ! swift build -c release --product AuraScanner 2>&1 | tee "$BUILD_LOG" | grep -E "error|warning: unre" ; then :; fi
if grep -q "error:" "$BUILD_LOG"; then echo "Build FAILED"; exit 1; fi
swift build -c release --product aura >/dev/null
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/AuraScanner"

# Skip re-signing when nothing changed: each ad-hoc signature is a new code identity, and macOS then asks for
# camera access again.
mkdir -p build
HASH_FILE="build/.app-hash"
NEW_HASH="$(shasum -a 256 "$BIN" "$BIN_DIR/aura" scripts/Info.plist scripts/AppIcon.icns | shasum -a 256 | cut -d' ' -f1)"
if [[ -d "$APP" && -f "$HASH_FILE" && "$(cat "$HASH_FILE")" == "$NEW_HASH" ]]; then
  echo "App unchanged: $APP"
else
  NEW="build/.AuraScanner-new.app"
  rm -rf "$NEW"
  mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources" "$NEW/Contents/Helpers"
  cp "$BIN" "$NEW/Contents/MacOS/AuraScanner"
  cp "$BIN_DIR/aura" "$NEW/Contents/Helpers/aura"     # the CLI, signed with the app
  cp scripts/Info.plist "$NEW/Contents/Info.plist"
  cp scripts/AppIcon.icns "$NEW/Contents/Resources/AppIcon.icns"   # regenerate with: swift scripts/make-icon.swift scripts/AppIcon.icns
  codesign --force --sign - "$NEW/Contents/Helpers/aura"
  codesign --force --sign - "$NEW"
  rm -rf "$APP"
  mv "$NEW" "$APP"
  echo "$NEW_HASH" > "$HASH_FILE"
  echo "Built $APP"
fi
if [[ "${1:-}" == "run" ]]; then
  shift
  open "$APP" --args "$@"
fi
exit 0
