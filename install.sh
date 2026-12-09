#!/bin/zsh
# Builds Desk Pet, installs it to /Applications, and removes the build output.
set -euo pipefail
cd "${0:A:h}"

APP="/Applications/Desk Pet.app"
OLD="$HOME/Applications/Desk Pet.app" # where earlier versions installed it
STAGE="build/Desk Pet.app"

swift build -c release --product DeskPet
rm -rf build && mkdir -p "$STAGE/Contents/MacOS"
cp .build/release/DeskPet "$STAGE/Contents/MacOS/DeskPet"
cp Resources/Info.plist "$STAGE/Contents/Info.plist"
mkdir -p "$STAGE/Contents/Resources" && cp Resources/spritesheet.png "$STAGE/Contents/Resources/"
codesign --force --sign - "$STAGE" >/dev/null

osascript -e 'tell application id "local.deskpet" to quit' >/dev/null 2>&1 || true
mkdir -p "$HOME/.desk-pet/sessions"
rm -rf "$APP" "$OLD" && cp -R "$STAGE" "$APP"
rm -rf build .build

echo "Installed $APP"
[[ "${1:-}" == "--open" ]] && open "$APP"
exit 0
