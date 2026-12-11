#!/bin/bash
# Copyright (c) 2026 Daniel Bates, BatesAI (https://batesai.org). All rights reserved.
# Licensed under the PolyForm Noncommercial 1.0.0 license plus the BatesAI Commercial Use Addendum. See LICENSE.
#
# Builds Spotlight Broom from the source tree. The source tree may live in a cloud-synced folder,
# so this script copies it to a local build folder first and never writes build output back into the source.
#
# Usage: scripts/build-app.sh [--no-test] [--no-install]
#   BROOM_BUILD_DIR    default ~/Downloads/spotlight-broom-build   (throwaway)
#   BROOM_ARCHIVE_DIR  default ~/Downloads/spotlight-broom-archive (old builds are moved here)
#   BROOM_INSTALL_DIR  default /Applications
set -euo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="${BROOM_BUILD_DIR:-$HOME/Downloads/spotlight-broom-build}"
ARCHIVE="${BROOM_ARCHIVE_DIR:-$HOME/Downloads/spotlight-broom-archive}"
INSTALL_DIR="${BROOM_INSTALL_DIR:-/Applications}"
APP="Spotlight Broom.app"
BIN="SpotlightBroom"
VERSION="$(tr -d '[:space:]' < "$SRC/VERSION")"

RUN_TESTS=1
INSTALL=1
for arg in "$@"; do
  case "$arg" in
    --no-test) RUN_TESTS=0 ;;
    --no-install) INSTALL=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

mkdir -p "$BUILD"
rsync -a --delete --exclude '.git' --exclude '.build' --exclude 'dist' "$SRC/" "$BUILD/"
cd "$BUILD"

if [ "$RUN_TESTS" = 1 ]; then
  swift test
fi
swift build -c release
BIN_PATH="$(swift build -c release --show-bin-path)/$BIN"

STAGE="$BUILD/dist/$APP"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN_PATH" "$STAGE/Contents/MacOS/$BIN"
sed "s/@VERSION@/$VERSION/g" "$SRC/scripts/Info.plist.template" > "$STAGE/Contents/Info.plist"
cp "$SRC/LICENSE" "$STAGE/Contents/Resources/LICENSE"
# Ad-hoc signature only. There is no Developer ID or notarization in this project.
codesign --force --sign - "$STAGE"
codesign --verify --strict "$STAGE"

ZIP="$BUILD/dist/SpotlightBroom-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$STAGE" "$ZIP"
echo "Built $STAGE"
echo "Zip   $ZIP"

if [ "$INSTALL" = 1 ]; then
  # One running copy at a time: stop this app before replacing it.
  if pgrep -x "$BIN" >/dev/null; then
    pkill -TERM -x "$BIN" || true
    sleep 2
  fi
  mkdir -p "$ARCHIVE"
  if [ -d "$INSTALL_DIR/$APP" ]; then
    OLD_VERSION="$(defaults read "$INSTALL_DIR/$APP/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo unknown)"
    mv "$INSTALL_DIR/$APP" "$ARCHIVE/Spotlight Broom-$OLD_VERSION-$(date +%Y%m%d-%H%M%S).app"
    echo "Archived previous build to $ARCHIVE"
  fi
  cp -R "$STAGE" "$INSTALL_DIR/$APP"
  echo "Installed $INSTALL_DIR/$APP ($VERSION). Not launched; open it yourself or via 'open -g'."
fi
