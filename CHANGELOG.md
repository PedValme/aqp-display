# Changelog

## 0.2.1

- Stop re-applying a saved scale after three attempts in a row when the monitor or macOS keeps reverting it, and say so
  in the menu. Before, the screen could keep switching modes (#12).
- A scale list install that fails no longer leaves an undo entry when the list was not changed by the app (#10, thanks
  to @shiwng).

## 0.2.0

- Adjust the brightness of external monitors from the menu, on monitors that report it over DDC/CI. The app remembers
  the last level set with the slider and brings it back when the monitor reconnects, on wake and when the app opens. A
  change made with the monitor's own buttons is kept only if you open the menu afterwards (see the README).

## 0.1.4

- From this version on, releases are immutable: GitHub does not let their files or tag change once published. The app
  and the CLI work as in 0.1.3.

## 0.1.3

- Fall back to a LaunchAgent when macOS rejects **Open at Login** registration for the app (#8).
- A cancelled undo no longer leaves an empty folder under `undone/` (#9, thanks to @shiwng).

## 0.1.2

- Never send a DDC command to another monitor of the same model when the target reports EDID serial 0: the service
  must sit on the target's own port, or the command fails (#7).
- Build with Swift 6.3 or later (was 6.4), and run `./check` on every pull request.

## 0.1.1

- Install with one terminal command, or download `AQP-Display.dmg`, for Apple Silicon.
- Sign the app by its bundle identifier, so **Open at Login** keeps working across later updates. On a Mac that used
  it with a development build from before 0.1.1 it can still fail (see Known issues in the README).
- Add **Show 1x Sizes** and remember the chosen variant for saved scales and favorites.
- Install or undo a finer scale list for an external monitor from the menu bar.
- Build the scale list for the panel as built when the monitor is rotated.
- Add an **Open at Login** toggle to the bundled menu-bar app.
- Re-apply saved display scales when the menu-bar app launches.

## 0.1.0

First public release.

- Menu-bar app and CLI to list a display's HiDPI and 1x scales and switch between them, remembered per display and
  re-applied after a reconnect or wake.
- `override show|plan|install|undo`: write a finer scale list for any panel size to the system display override,
  through the macOS administrator prompt, with backups and undo.
- Favorite scales per display, and a native / scaled label on every scale.
- `ddc get|set` and `input` over DDC/CI on Apple Silicon, with confirmation or `--yes`; power-mode writes also need
  `--allow-power`.
- Identical monitors (no EDID serial, or the same one) keep separate settings and are addressed over DDC by port.
  A pair where only one monitor reports no serial was fixed in 0.1.2.
- macOS 14 or later, Apple Silicon only.
