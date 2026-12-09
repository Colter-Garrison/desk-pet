#!/bin/zsh
# Installs or removes Desk Pet: the app and its Claude Code mod.
#
#   curl -fsSL https://raw.githubusercontent.com/Colter-Garrison/desk-pet/main/desk-pet.sh | zsh -s install
#   curl -fsSL https://raw.githubusercontent.com/Colter-Garrison/desk-pet/main/desk-pet.sh | zsh -s uninstall
#
# Install downloads the prebuilt app from the latest GitHub release (no Xcode needed),
# checks it against its published checksum, puts it in /Applications (or ~/Applications
# when /Applications isn't writable), and installs the mod with the Claude CLI.
# Running install again updates both.
set -euo pipefail

REPO="Colter-Garrison/desk-pet"
PLUGIN="desk-pet@desk-pet"
MARKETPLACE="desk-pet"
DATA="$HOME/.desk-pet"
APP_NAME="Desk Pet.app"
APP_LOCATIONS=("${DESK_PET_APPS_DIR:-/Applications}/$APP_NAME" "$HOME/Applications/$APP_NAME")

say() { print -r -- "desk-pet: $*" }
fail() { print -r -- "desk-pet: $*" >&2; exit 1 }

# The claude command on PATH, else the one the Claude desktop app keeps for itself.
find_claude() {
  if command -v claude >/dev/null 2>&1; then
    command -v claude
    return
  fi
  local found=("$HOME/Library/Application Support/Claude"/claude-code*/**/claude.app/Contents/MacOS/claude(N.om))
  (( ${#found} )) && print -r -- "${found[1]}"
}

quit_app() {
  osascript -e 'tell application id "local.deskpet" to quit' >/dev/null 2>&1 || true
}

install_app() {
  local major="${$(sw_vers -productVersion)%%.*}"
  (( major >= 26 )) || fail "Desk Pet needs macOS 26 or later (this Mac has $(sw_vers -productVersion))."

  local tmp; tmp="$(mktemp -d)"
  trap "rm -rf '$tmp'" EXIT
  local base="https://github.com/$REPO/releases/latest/download"
  say "downloading the app"
  curl -fsSL -o "$tmp/Desk-Pet.zip" "$base/Desk-Pet.zip" || fail "couldn't download $base/Desk-Pet.zip"
  curl -fsSL -o "$tmp/Desk-Pet.zip.sha256" "$base/Desk-Pet.zip.sha256" || fail "couldn't download the checksum"
  (cd "$tmp" && shasum -a 256 -c -s Desk-Pet.zip.sha256) || fail "the download doesn't match its checksum; try again"
  ditto -x -k "$tmp/Desk-Pet.zip" "$tmp/unzipped"

  local dest="${APP_LOCATIONS[1]}"
  if [[ ! -w "${dest:h}" ]]; then
    dest="${APP_LOCATIONS[2]}"
    mkdir -p "${dest:h}"
  fi
  quit_app
  local old; for old in $APP_LOCATIONS; do rm -rf "$old"; done
  ditto "$tmp/unzipped/$APP_NAME" "$dest"
  xattr -dr com.apple.quarantine "$dest" 2>/dev/null || true
  mkdir -p "$DATA/sessions"
  say "installed the app at $dest"
  APP_PATH="$dest"
}

install_mod() {
  local claude; claude="$(find_claude)" || true
  if [[ -z "$claude" ]]; then
    say "couldn't find Claude Code. Install the mod by typing this in a Claude Code session:"
    say "  /plugin install desk-pet --marketplace $REPO"
    return
  fi
  if "$claude" plugin marketplace list 2>/dev/null | grep -q "$MARKETPLACE"; then
    "$claude" plugin marketplace update "$MARKETPLACE" >/dev/null
  else
    "$claude" plugin marketplace add "$REPO" >/dev/null
  fi
  if "$claude" plugin list 2>/dev/null | grep -q "$PLUGIN"; then
    "$claude" plugin update "$PLUGIN" >/dev/null
    say "updated the Claude Code mod"
  else
    "$claude" plugin install "$PLUGIN" >/dev/null
    say "installed the Claude Code mod"
  fi
}

do_install() {
  install_app
  install_mod
  open "$APP_PATH"
  say "done. Quit and reopen Claude (or start a new chat) and your sessions show up on the pet."
}

do_uninstall() {
  local claude; claude="$(find_claude)" || true
  if [[ -n "$claude" ]]; then
    "$claude" plugin uninstall "$PLUGIN" >/dev/null 2>&1 && say "removed the Claude Code mod"
    "$claude" plugin marketplace remove "$MARKETPLACE" >/dev/null 2>&1 || true
  else
    say "couldn't find Claude Code. Remove the mod with /plugin in a Claude Code session."
  fi

  quit_app
  local app; for app in $APP_LOCATIONS; do
    [[ -e "$app" ]] && rm -rf "$app" && say "removed $app"
  done
  defaults delete local.deskpet >/dev/null 2>&1 || true

  rm -rf "$DATA/sessions" "$DATA/inbox"
  local own=("$DATA"/spritesheet.{png,webp}(N))
  if (( ${#own} )); then
    say "kept your sprite sheet in $DATA"
  else
    rm -rf "$DATA"
  fi
  say "done. Quit and reopen Claude so open chats stop loading the mod."
}

case "${1:-}" in
  install) do_install ;;
  uninstall) do_uninstall ;;
  *) print "usage: desk-pet.sh install | uninstall"; exit 2 ;;
esac
