# aqp-display: design

A macOS menu-bar app and CLI for HiDPI scaling and the monitor input switch on Apple Silicon. The decisions behind it are in [decisions/](decisions/README.md).

## Technical findings
- **Scaling.** A HiDPI scale list is a system display override,
  `/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-<vid>/DisplayProductID-<pid>`, with a
  `scale-resolutions` array; writing it needs administrator rights. macOS then lists the modes through the public API
  (`CGDisplayCopyAllDisplayModes`), so switching between them is public API too. Backing stores are capped at 7680 px
  wide on Pro/Max chips. macOS rereads an override when the display is reconnected (a cable replug); a TV's standby
  keeps the link and is not enough.
- **DDC.** The Apple Silicon path is the private `IOAVServiceCreateWithService` and `IOAVServiceReadI2C/WriteI2C`
  (as in m1ddc). Some monitors answer every VCP read with their input reply: the CLI rejects a reply whose VCP code
  does not match. Some TVs reject DDC writes over HDMI (IOKit 0xE0114000).
- **Power.** Disconnecting a display (`CGSConfigureDisplayEnabled`), DDC 0xD6, `pmset displaysleepnow` and
  `IOAVControllerSleepDisplay`/`WakeDisplay` were tried. Sleep and wake through the controller work for seconds; after
  about an hour without signal the measured monitor and USB-C→HDMI adapter showed a placeholder EDID and only an
  adapter replug restored them. DDC cannot wake a monitor from standby. Vendor-specific VCP codes (0xE0-0xFF) can hold power or factory
  functions on some monitors: `ddc set` writes them like any other code, after confirmation or `--yes`, so only write
  a vendor code you know.
- **Ports.** A display's transport (DP→DP, DP→HDMI) is in the IORegistry under its `DCPEXT<n>`; only the branch of
  the Mac's own HDMI port has a CEC service. Targets are matched by EDID, never "first external".

## Design
- **Form.** A native menu-bar app (SwiftUI `MenuBarExtra`) plus the CLI `aqp-display`, both on the `DisplayCore`
  library.
- **Scaling.** The menu lists external displays first and offers **Add More Scales…** using the same default plan as
  `aqp-display override install`. It offers undo when a valid backup exists. Inline confirmations show the entry
  counts and ask the user to unplug and replug the monitor's cable afterward. The menu checks the plan and installed
  list again at confirmation and keeps progress and the result when the administrator prompt closes the window.
  The menu and `aqp-display override show|plan|install|undo` share the installer, which preserves other plist keys
  and keeps undo history in `~/Library/Application Support/aqp-display/overrides/`. Modes switch with
  `CGConfigureDisplayWithDisplayMode`; the menu shows the scales as "looks like" widths with a slider and a list, the
  CLI takes `scale <display> <width>`. The chosen mode is remembered per display and re-applied at launch, after a
  reconnect or wake.
- **Input switch.** `ddc get|set` and `input` use `IOAVService` on the EDID-matched display. Writes need confirmation
  or `--yes`. The input switch reads VCP 0x60 back and prints `(confirmed, current=N)` or `(unconfirmed)`. Both exit
  with status 0. Automation (a Stream Deck plugin, a shortcut) calls the CLI at `~/.local/bin/aqp-display`.
- **Brightness.** The menu reads VCP 0x10 on external displays when it opens and when displays change. The slider
  uses the monitor's reported maximum. DDC reads and writes run serially off the main actor, with one pending slider
  value per monitor and a 100 ms interval after each write. The app rechecks the EDID and port before writing.
  A successful release or discrete adjustment saves the percentage by display preference key. Menu-open reads
  update existing entries after a change on the monitor, except after a restore that did not reach it. Only an awake reconnect
  starts a restore of the saved percentage. For about twenty seconds after it,
  the app checks the level every two seconds and writes the saved one again if it differs, because a monitor can
  answer late or load its own preset after coming back. The delay leaves reads and slider changes free to run.
  Afterwards, or on sleep, removal or new slider input, the restore ends and the saved value waits for the next
  reconnect.
  Presence is tracked on settled display snapshots. Monitors missing at wake settle that were present before sleep
  are awaited through any further sleeps. Their first return counts as wake, including if they were unplugged
  during sleep. Another unplug and replug while awake counts as a reconnect. The slider stays disabled until the
  wake settles, and opening the menu substitutes for a missing wake notification and queues the menu read.
- **Power.** Out of scope: the app never cuts a display's signal or disconnects it on its own (see Technical
  findings); a power-mode write happens only when the user runs `ddc set … 0xd6 … --allow-power`.
- **Install.** Built locally, signed ad hoc: the CLI with `scripts/install-cli.sh`, the menu app with
  `scripts/bundle-app.sh`.
- **Check.** `./check`: `swift build` + `swift test`, with unit tests for the plist encoding, the scale list, mode
  choice, menu override confirmation and DDC framing. Hardware calls sit behind protocols, so tests do not touch a screen.

## Risks
- Private APIs can change with a macOS update. `IOAVService*` (DDC) and `CoreDisplay_DisplayCreateInfoDictionary`
  (telling identical monitors apart by port) are weak-linked: if one disappears, only that feature stops.
- Override plists have been honoured for over a decade, though a Sonoma bug sometimes skipped them after wake.
- The dead link after a long signal loss belongs to the adapter or the monitor; the app avoids causing it.
