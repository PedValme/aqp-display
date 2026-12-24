# Design decisions

One file per technical decision that still holds: what was decided, its limits, and why. A decision that replaces
another says so, and the old file is updated or removed.

- [0001](0001.md) Shape: a menu-bar app plus a CLI
- [0002](0002.md) Stack: Swift 6, macOS 14+, Apple Silicon, no dependencies
- [0003](0003.md) Scaling through the display override and the public mode API
- [0004](0004.md) Input switch through DDC over IOAVService
- [0005](0005.md) Rejected: switching a display off and on from the app
- [0006](0006.md) Favorite scales by right-click
- [0007](0007.md) Native or scaled label on every scale
- [0008](0008.md) Identical monitors told apart by port
- [0009](0009.md) External brightness through DDC, always brought back
- [0010](0010.md) 1x sizes behind a switch, off by default
