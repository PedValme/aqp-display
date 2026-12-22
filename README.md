# aqp-display

A lightweight, open-source HiDPI scaler and monitor input switcher for macOS on Apple Silicon: a menu-bar app and a
command-line tool.

macOS offers few sharp ("HiDPI") sizes on monitors that are not 4K or 5K, such as 1440p, ultrawide and super-ultrawide
panels. aqp-display writes a finer scale list for your monitor, lets you pick any of those sizes from the menu bar or
the command line, remembers the choice per display, and switches the monitor's input over DDC/CI, so a script or a
Stream Deck button can move a shared monitor between your Mac and another computer.
The menu also adjusts brightness on external monitors that report it over DDC/CI.

<p align="center">
  <picture>
    <source srcset="site/screenshot-dark.png" media="(prefers-color-scheme: dark)">
    <img src="site/screenshot.png" width="340" alt="AQP Display's menu: the current scale of an external monitor, its brightness, a favorite, a slider and the list of scales">
  </picture>
</p>

## Who it is for
- Apple Silicon Macs with an external monitor where macOS shows too few sizes, or only blurry ones.
- Mac + PC desks that share one monitor and want to switch its input without the monitor's buttons.
- People who want a scriptable CLI for both.

## Requirements and limits
- Apple Silicon, macOS 14 (Sonoma) or later. It has only been tested on macOS 27: the code targets macOS 14 without
  newer APIs, but runs on earlier versions are untested. Intel Macs are not supported (the DDC path used here exists only on Apple Silicon).
- DDC uses Apple's private `IOAVService` functions. A macOS update can break them; fixes are best effort.
- Not on the App Store. Release builds are signed ad hoc and are not notarized.
- Some monitors or TVs ignore DDC writes (some TVs reject them over HDMI), and some answer reads incorrectly.
  The brightness slider requires a valid brightness reply. A grey line tells you when the DDC connection fails
  or when the monitor does not report brightness.

## Install

### One command

```sh
curl -fsSL https://raw.githubusercontent.com/PedValme/aqp-display/main/install.sh | bash
```

The installer verifies both archives against the release checksums, installs AQP Display in `/Applications` or
`~/Applications`, and opens it. It puts the CLI in `~/.local/bin/aqp-display` and runs without administrator access.
To pin a release that includes both archives, replace `| bash` with `| AQP_DISPLAY_VERSION=0.1.1 bash`, using the
version you want.

To restore a previous scale list, run **Undo Scale List Change…** if available, or
`~/.local/bin/aqp-display override undo <display>` before uninstalling.

```sh
curl -fsSL https://raw.githubusercontent.com/PedValme/aqp-display/main/install.sh | bash -s -- --uninstall
```

Add `--purge` after `--uninstall` to delete saved scales and other saved data from
`~/Library/Application Support/aqp-display`. Any override backups are kept.

### Install with an AI agent

Ask your agent to run `curl -fsSL https://raw.githubusercontent.com/PedValme/aqp-display/main/install.sh | bash`,
check that the AQP Display icon appears in the menu bar, and run `~/.local/bin/aqp-display list` to confirm it lists
your displays.

### Homebrew

Install the formula from the tap and copy the app to Applications, as its caveats also show.

```sh
brew install pedvalme/tap/aqp-display
cp -R "$(brew --prefix aqp-display)/AQP Display.app" /Applications/
open -a "/Applications/AQP Display.app"
```

Use `~/Applications` if you need a folder you can write to. Move the old app out of Applications before copying an update.

### Download the disk image

Download `AQP-Display.dmg` from the [latest release](https://github.com/PedValme/aqp-display/releases/latest), open it,
and drag **AQP Display** to **Applications**. Try opening the app once. When macOS blocks it, go to **System Settings →
Privacy & Security**, click **Open Anyway**, and confirm **Open**. You only need to do this on first open. The app is
signed ad hoc and isn't notarized because the project has no paid Apple Developer ID certificate. You can inspect the
source in this repository or build it yourself.

For the CLI, download `aqp-display-cli-arm64.tar.gz` and `SHA256SUMS` from the same release. The checksum verifies that
the archive is intact but does not verify who made it. In the download folder, verify and extract the archive:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing &&
mkdir -p ~/.local/bin &&
tar -xzf aqp-display-cli-arm64.tar.gz -C ~/.local/bin
```

The `xattr` command removes the download quarantine flag so macOS can run the unnotarized CLI.

```sh
xattr -d com.apple.quarantine ~/.local/bin/aqp-display 2>/dev/null || true
```

### Build from source

You need a Swift 6.3 or later toolchain (Xcode or its command line tools); older toolchains stop at
`swift-tools-version: 6.3`. The built app runs on macOS 14 or later, whatever macOS you build it on.

```sh
git clone https://github.com/PedValme/aqp-display.git
cd aqp-display
./check                      # build and run the tests
scripts/install-cli.sh       # installs the CLI at ~/.local/bin/aqp-display
scripts/bundle-app.sh        # builds "build/AQP Display.app" (menu-bar app)
```

Copy `build/AQP Display.app` to `/Applications` if you like. An app you build yourself usually opens without a warning;
if macOS blocks it, use **System Settings → Privacy & Security → Open Anyway**.

Launch the `.app` bundle, preferably from `/Applications`, and enable **Open at Login** in the menu to start it
when you log in.

macOS's default `PATH` omits `~/.local/bin`. Add it to `PATH` or call `~/.local/bin/aqp-display`.

## Getting more scales: the display override
macOS reads a monitor's list of sizes from a system "display override" file under
`/Library/Displays/Contents/Resources/Overrides/`.

In the menu bar, find your external monitor and choose **Add More Scales…** or **Replace Scale List…** below its
slider. Review the sizes that will be added or removed, then choose **Install** and enter your administrator
password. Select **Undo Scale List Change…** to restore the previous list when a backup is available.

**After an install or undo, unplug and replug the monitor's cable.** macOS reads the list on reconnect.
Turning the monitor off and on with its remote or power button is often not enough.

From the command line:

```sh
aqp-display list                       # your displays, their IDs and current mode
aqp-display override show <display>    # what is installed now
aqp-display override plan <display>    # what would be installed, and the difference
aqp-display override install <display> # write it (asks for your administrator password)
aqp-display override undo <display>    # restore the previous file
```

The menu and CLI use the same default plan, which keeps the panel's aspect ratio. Below the native width, it
offers 1x sizes every 32 pixels starting at half the panel's width. From the native width up to twice that
width, it offers both 1x and HiDPI sizes every 64 pixels. A HiDPI entry of width W looks like W/2.
`--min`, `--max`, `--step`, `--hidpi-from` and `--hidpi-step` change the plan. With
`plan`, `--out FILE` writes the plan to a file; with `install`, it writes that file before asking to install.

Every install keeps a backup in `~/Library/Application Support/aqp-display/overrides/`. Install and undo are the
only steps that run with administrator rights.

## Choosing a scale
From the menu bar: click a display's size, or use its slider. Right-click a size to mark it as a favorite; favorites
show at the top. A **native** mode is sharp because its pixels match the panel's. It uses HiDPI at half the panel's
size or 1x at its full size. A **scaled** mode renders at another pixel size and is resampled, so it looks a little
softer.

Turn on **Show 1x Sizes** to choose 1x variants, or use `aqp-display scale <display> <width>x<height> --1x`.

From the command line:

```sh
aqp-display scales <display>            # available sizes, the current one marked
aqp-display scale <display> 2560        # switch to "looks like 2560 wide"
aqp-display scale <display> 2560x1440 --dry-run
aqp-display favorites <display>
aqp-display favorite add <display> 1920x1080
aqp-display reapply                     # re-apply every display's saved size
```

A display is selected by its numeric ID, `main`, or a case-insensitive part of its name. The menu app re-applies each
display's saved size at launch, after a reconnect or wake.

## Adjusting an external monitor's brightness

Each external monitor that reports its brightness over DDC/CI has a slider under its current scale in the menu. It can
work even when the monitor's own menu locks brightness in some picture modes.

**The app always brings back the last brightness you set with the slider**: when the monitor reconnects, when the Mac or
its screens wake, and when the app opens. It then checks the level for about 20 seconds, because some monitors load
their picture mode's brightness a few seconds after coming back; you may see the brightness change and return.

What this means for the monitor's own buttons:
- If you change the brightness with them and then open the menu, the app keeps the new level.
- **If you do not open the menu, the next wake, reconnect or launch puts back the previous level.**
- A change made with them during those 20 seconds is undone. A move of the slider is kept.

If a monitor did not accept the saved level, the app keeps it for the next time instead of taking the monitor's.

If you never move a monitor's slider, the app never changes its brightness. The one exception is two identical monitors
that report the same serial number: they share the saved level while only one of them is connected. To forget all
levels, quit the app, delete `~/Library/Application Support/aqp-display/brightness.json` and open it again.

## Switching the monitor's input (DDC/CI)

```sh
aqp-display input <display>             # current input value
aqp-display input <display> 15 --yes    # switch to input 15
aqp-display ddc get <display> 0x10      # read any VCP code (here, brightness)
aqp-display ddc set <display> 0x10 50 --yes
```

Input values depend on the monitor (common ones: 15 = DisplayPort 1, 17 = HDMI 1, 18 = HDMI 2): read the current one
first. Every write asks for confirmation, or needs `--yes` when run from a script. The input switch reads the value
back and prints `(confirmed, current=N)` or `(unconfirmed)`. It exits with status 0 in both cases, so scripts that
need certainty should check the output.

Power-mode writes (VCP 0xD6) are refused unless you also pass `--allow-power`: some monitor and adapter pairs do not
come back from a DDC power-off without a physical replug.

For a Stream Deck, a shortcut or another GUI app, call the CLI by its full path, `~/.local/bin/aqp-display`, since GUI
apps start with a minimal `PATH`.

## Files it writes
- `~/Library/Application Support/aqp-display/`: saved sizes, favorites, brightness settings (`brightness.json`)
  and override backups.
- `/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-<vid>/DisplayProductID-<pid>`: only on
  `override install` or `override undo`, with your administrator password.

To restore the scale lists before removing aqp-display, choose **Undo Scale List Change…** in the menu for each
display you changed until the option disappears. If the menu says it can't read the monitor's scale list, or from
the command line, run `override undo` once per install until it says «Nothing to undo». Each undo restores the file
that was there before that install or removes the file aqp-display created. It replaces any changes another tool made
to that file after the last install. If you used the one-command installer, finish with its
[uninstall command](#one-command); otherwise delete the app, `~/.local/bin/aqp-display` and
`~/Library/Application Support/aqp-display/`. If present, also remove
`~/Library/LaunchAgents/com.aqpintelligence.display.open-at-login.plist` if its Label is
`com.aqpintelligence.display.open-at-login`.

## Known issues
Open bugs are tracked in [issues labelled `bug`](https://github.com/PedValme/aqp-display/issues?q=is%3Aissue+is%3Aopen+label%3Abug).
The ones you are most likely to meet:
- **Open at Login after an update.** If macOS rejects registration because it remembers an older build,
  the switch falls back to a LaunchAgent. macOS may list it as “open” in Login Items.
- **Undo replaces later edits by other tools.** `override undo` restores the file from before the last install,
  replacing changes another tool made after that install (the replaced file is kept under `undone/`).
- Tested only on macOS 27 with a few monitors. If something does not work with yours, please open an issue with the
  monitor model and how it is connected.

## Contributing
Issues and pull requests are welcome. Reports from monitors, adapters and macOS versions not yet tested are especially
useful: the issue form asks for what is needed to reproduce. `./check` must pass, and it runs on every pull request. The design is in [docs/design.md](docs/design.md) and the
technical decisions in [docs/decisions/](docs/decisions/README.md). Report security problems privately, as
[SECURITY.md](SECURITY.md) explains.

## License
MIT, see [LICENSE](LICENSE).
