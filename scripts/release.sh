#!/bin/zsh
# Publishes a GitHub release with the prebuilt app that desk-pet.sh installs.
# Usage: scripts/release.sh 0.2.0
# Set the same version in Resources/Info.plist and mod/.claude-plugin/plugin.json first.
set -euo pipefail
cd "${0:A:h}/.."

VERSION="${1:?usage: scripts/release.sh <version>}"
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
[[ "$PLIST_VERSION" == "$VERSION" ]] || { echo "Info.plist says $PLIST_VERSION, not $VERSION" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Commit your changes first" >&2; exit 1; }

scripts/build-app.sh
ditto -c -k --keepParent "build/Desk Pet.app" build/Desk-Pet.zip
(cd build && shasum -a 256 Desk-Pet.zip > Desk-Pet.zip.sha256)

gh release create "v$VERSION" build/Desk-Pet.zip build/Desk-Pet.zip.sha256 \
  --title "Desk Pet $VERSION" --target "$(git rev-parse HEAD)" --generate-notes
rm -rf build .build
