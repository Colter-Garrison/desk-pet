# Desk Pet

A small pet that floats above every app and shows what your Claude Code sessions are doing.
It has two parts:

- **Desk Pet.app**: a SwiftUI menu bar app that draws the pet in a floating panel with
  Liquid Glass controls. Its source is the top of this repository.
- **The desk-pet mod** (`mod/`): a Claude Code mod that writes each session's state for the
  app and carries your messages back.

## Install

You need macOS 26 or later. In Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/Colter-Garrison/desk-pet/main/desk-pet.sh | zsh -s install
```

That downloads the app from the latest release, checks it against its published checksum,
installs it in `/Applications`, installs the Claude Code mod, and opens the pet. Quit and
reopen Claude (or start a new chat) and your sessions show up on the pet. Run the same
command again to update.

If you only use the Claude desktop app and have no `claude` command, the script uses the one
the app keeps for itself. If it can't find either, it tells you to type this in a Claude Code
session instead:

```
/plugin install desk-pet --marketplace Colter-Garrison/desk-pet
```

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/Colter-Garrison/desk-pet/main/desk-pet.sh | zsh -s uninstall
```

That removes the mod, the app, its settings, and `~/.desk-pet` (keeping a sprite sheet you
added there). Quit and reopen Claude afterward so open chats stop loading the mod.

## Your own pet

The app ships with Bramble. To use another pet, put its sprite sheet at
`~/.desk-pet/spritesheet.png` (or `.webp`); the app picks it up within two seconds. It uses
the Codex pet layout: 8 columns of 192x208 cells, rows idle, running-right, running-left,
waving, jumping, failed, waiting, running, review, then two rows of 16 look directions.
Nine-row sheets work too, without the pet looking toward the pointer.

## Using it

- Click the pet to show or hide the controls. Without them it's just the pet and a small status pill.
- Drag the pet to move it. It remembers where you put it.
- Control-Option-P hides and shows it from anywhere. The menu bar paw does too, and fills in
  when a session needs you.
- A hidden pet comes back by itself when a session finishes or needs you. If you quit the app,
  the next turn in any session reopens it.
- Right-click the pet for size, the chime, and quit.

Status colors, in the minimal bar and the dot on the status card:

| Color | Meaning |
| --- | --- |
| Grey | Idle |
| Blue | Working |
| Green | Done, ready for you to look |
| Amber | Needs your permission or an answer |
| Red | Hit an error |

The controls: message the session, see notifications, stop the current turn, open the chat in
Claude. Click a notification, or the status card, to open the chat it came from. With no
session open, clicking the card starts Claude.
With more than one session open, the arrows on the status card pick which session the
message and stop buttons go to; the pet itself always shows the one that most needs you.

## How the two parts talk

Everything goes through `~/.desk-pet`. Nothing leaves the machine.

- `sessions/<session id>.json`: the mod writes the session's status, current activity, last
  reply, and recent events. It refreshes every few seconds; the app ignores a file that has
  gone quiet for 20 seconds.
- `inbox/<session id>/*.json`: the app leaves `{"type":"message","text":...}` or
  `{"type":"stop"}`; the mod reads and deletes them within a second.

## Working on it

Building the app needs Xcode 26 or later. `./install.sh --open` builds this folder's app,
installs it at `/Applications/Desk Pet.app` and opens it. To run the mod from this folder
instead of the installed copy, start Claude Code with `--plugin-dir ./mod`, and run its tests
with `claude plugin test mod`.

To publish a release, set the version in `Resources/Info.plist` and
`mod/.claude-plugin/plugin.json`, commit, push, then run `scripts/release.sh <version>`.

## License

MIT. See `LICENSE`.
