#!/bin/zsh
# Builds Desk Pet for Apple silicon and Intel and assembles "build/Desk Pet.app".
# Used by install.sh and scripts/release.sh; needs Xcode 26 or later.
set -euo pipefail
cd "${0:A:h}/.."

ARCHS=(--arch arm64 --arch x86_64)
STAGE="build/Desk Pet.app"

swift build -c release --product DeskPet $ARCHS
BIN="$(swift build -c release --product DeskPet $ARCHS --show-bin-path)/DeskPet"

rm -rf build && mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN" "$STAGE/Contents/MacOS/DeskPet"
cp Resources/Info.plist "$STAGE/Contents/Info.plist"
cp Resources/spritesheet.png "$STAGE/Contents/Resources/"
codesign --force --sign - "$STAGE" >/dev/null
