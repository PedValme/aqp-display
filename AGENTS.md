# aqp-display — for agents and contributors

A macOS menu-bar app and CLI for HiDPI display scaling and the monitor input switch over DDC; automation (for
example a Stream Deck plugin) calls the CLI. Its design is in [docs/design.md](docs/design.md) and its technical
decisions in [docs/decisions/](docs/decisions/README.md). Project files are in English.

## This repository
- Swift 6 package: `DisplayCore` (library), `aqp-display` (CLI) and `AQPDisplayMenu` (menu-bar app); macOS 14 or
  later on Apple Silicon (tested on macOS 27 only), no third-party dependencies. Build with `swift build`, see
  `swift run aqp-display --help` for `list`, `scales`, `scale` and `reapply`, run the menu with
  `swift run AQPDisplayMenu` or bundle it with `scripts/bundle-app.sh`.
- Check: `./check` (`swift build` + `swift test`). Run it before every commit and pull request. It passes Swift Testing's macro plugin
  path explicitly because SwiftPM sometimes fails to find it (see the script).
- Releasing uses `scripts/release.sh <version>` from a clean tree with a matching version in `scripts/Info.plist`.
  It runs `./check` and writes the arm64 release assets to `build/release/`; check them before publishing.
  `scripts/publish.sh <version>` then publishes the GitHub release with the version's CHANGELOG notes, updates the
  Homebrew formula, and fails unless the release is immutable and the published formula matches it
  (`scripts/update-formula.sh --check <version>`). Releases after 0.1.3 are immutable once published (files and tag),
  so a mistake needs a new version.
- Install the CLI at `$HOME/.local/bin/aqp-display` with `scripts/install-cli.sh`; automation started from a GUI app
  should call this exact path, because GUI apps start with a minimal `PATH`.
- `aqp-display override show|plan|install|undo <display>` inspects, previews, installs, or restores the display's
  scale list. Install and undo use the macOS administrator prompt; backups are in
  `~/Library/Application Support/aqp-display/overrides/`.
- `aqp-display ddc get|set` reads or writes a VCP code on the EDID-matched display. Writes to power mode (0xD6)
  also require `--allow-power`. Some monitor and adapter pairs need a physical replug to recover from DDC power-off.
  `aqp-display input <display> [<value> [--yes]]` uses VCP 0x60. Writes require confirmation or `--yes`.
  The read-back prints `(confirmed, current=N)` or `(unconfirmed)` and exits with status 0 either way.
- `aqp-display favorites <display>` lists saved favorites, marking the current scale with `*`. `aqp-display favorite
  add|remove <display> <width>[x<height>]` adds an available scale or removes a stored favorite.
- Never run a mode switch, an override install or a DDC write against a real display unless the person in front of
  it asked: tests use the protocols that stand in for the hardware.
- The app never cuts a display's signal or disconnects it: after a long signal loss some monitor and adapter pairs
  keep the link dead until a physical replug ([decision 0005](docs/decisions/0005.md)).
- Copy no code from other display utilities, whatever their licence; write your own.

## How a change reaches `main`
A branch, `check` green, and a pull request, merged by squash. Never weaken a check or a test to make it pass; fix
the cause or say why it fails.

## What goes here
What anyone may receive as it is: code, tests, the product's design and its technical decisions. Before you write anything, ask: would I hand this over as it is to this
product's audience? If not, it does not go here: strategy, market, commercial benchmarks (reproducible technical
measurements may go here), costs and margins, plans, status notes, internal measurements, the owner's notes, a
client's personal data and the names of private repositories and machines stay out of files, commits, pull requests,
issues and comments. This repository is public: nothing internal goes in any of them. A mixed file is split. When in
doubt, leave it out. Never print, paste or commit secrets.
