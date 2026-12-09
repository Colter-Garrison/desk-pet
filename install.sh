#!/bin/zsh
# Builds Desk Pet from this folder, installs it to /Applications, and removes the build
# output. For working on the app; friends use desk-pet.sh, which needs no Xcode.
set -euo pipefail
cd "${0:A:h}"

APP="/Applications/Desk Pet.app"

scripts/build-app.sh
osascript -e 'tell application id "local.deskpet" to quit' >/dev/null 2>&1 || true
mkdir -p "$HOME/.desk-pet/sessions"
rm -rf "$APP" && cp -R "build/Desk Pet.app" "$APP"
rm -rf build .build

echo "Installed $APP"
[[ "${1:-}" == "--open" ]] && open "$APP"
exit 0
