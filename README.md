# Unitor Control

A modern Mac replacement for emagic's **Unitor8 Control**: edit the routing presets, MIDI filters and LED
settings of emagic's USB MIDI interfaces (Unitor8, Unitor8 MkII, AMT8 and MT4) on current macOS. Plus the
first complete public description of the protocol these boxes are configured with.

![Unitor Control editing a routing preset: inputs across, outputs down, two pending changes outlined in orange](docs/images/patches.png)

emagic's interfaces still pass MIDI on today's Macs, because Apple ships the driver with macOS. But the only app
that could configure them ran on Mac OS 9, PowerPC Macs and Windows 2000. This project worked out how that app talks
to the boxes and rebuilt it.

## What it does

- **Finds your emagic interfaces** through Apple's own driver, and reads every box, including boxes chained
  behind another over RS-422.
- **Patches:** the 32 Patch Mode routing presets as an inputs × outputs matrix. Copy, paste, reset to factory, and
  recall a preset.
- **Filters:** per-port input and output filters for Computer Mode and Patch Mode (MTC, SysEx, Active Sensing,
  Tune Request, Clock & Transport, System Reset, Song Select).
- **Setup:** model, firmware, active preset, Patch Change, LED brightness, and the Unitor8's timecode mode.
- **Backups:** save everything to a standard `.syx` file and restore it, writing only what differs.
- **A demo interface,** so you can try it without hardware.

### Writing safely

Patch and setup writes go straight into the box's memory and are permanent, so Unitor Control:

1. collects your edits as a draft; nothing is sent while you click;
2. shows every change for review, and writes only when you confirm;
3. saves a backup of the whole interface before writing;
4. checks each value is still what it showed you, writes, then reads it back, and stops at the first mismatch;
5. can't send the commands that reprogram firmware or renumber boxes, and never writes the Global bytes the boxes
   depend on (emagic's own "initialise Global" broke boxes).

![The review sheet listing the change to preset 3 before writing](docs/images/review.png)

## Install

1. Download `Unitor-Control-<version>.zip` from the
   [latest release](https://github.com/tufacker/unitor-control/releases/latest) and unzip it.
2. Move **Unitor Control** to Applications.
3. The app is signed ad hoc, not notarised, so macOS stops it the first time. On macOS 15 or later, open it once,
   click **Done**, then go to **System Settings → Privacy & Security**, scroll to *"Unitor Control" was blocked*
   and click **Open Anyway**. On macOS 14, right-click the app, choose **Open**, then **Open** again. (Or clear
   the download flag in Terminal: `xattr -dr com.apple.quarantine "/Applications/Unitor Control.app"`.)

It's a universal app: Apple silicon and Intel.

Requirements: macOS 14 or later, and an emagic Unitor8, Unitor8 MkII, AMT8 or MT4 connected by USB. No driver to
install: Apple's emagic driver is part of macOS.

## Command-line tools

The Swift package also builds three small tools:

| Tool | What it does |
| --- | --- |
| `unitor list` / `unitor read <n>` / `unitor backup <n> <file.syx>` | List interfaces, print everything a box holds, or save a backup. Read-only |
| `unitor tags` / `unitor tag <name>` | List every connected box's ID tag; give an untagged box its first tag (a dry run first; writing needs its confirm code; see [docs/TAGGING.md](docs/TAGGING.md)) |
| `unitor-probe` | Send the harmless version request to every emagic port and print the replies |
| `unitor-sx "<port>" "<hex>"…` | Send SysEx to one port and print the replies. For research; every message passes the same guard as the app, with no override |

## The protocol

[docs/PROTOCOL.md](docs/PROTOCOL.md) is the specification: framing, every command, the routing format, every setup
section and field, the MT4's differences, and the safety rules. Each fact is tagged with how it was established.
[docs/RESEARCH.md](docs/RESEARCH.md) explains how it was recovered and credits the earlier work it builds on.
[docs/CONTROL-PANEL.md](docs/CONTROL-PANEL.md) maps each page of emagic's app to the protocol and to what Unitor
Control does, with a roadmap.

## Building from source

```sh
swift build                    # everything
swift test                     # the protocol, reading, writing and restore tests (simulated hardware)
swift run UnitorControl        # run the app
scripts/make-app.sh 1.0.0      # build dist/Unitor Control.app and a zip
```

Xcode 16 or later (Swift 6). `Sources/UnitorKit` holds the protocol, the safety rules, reading, planning,
writing and backups, with no UI; `Sources/UnitorControl` is the SwiftUI app. See
[docs/DEVELOPING.md](docs/DEVELOPING.md).

## Status

Tested with this app: reading AMT8s (firmware 2.04) and a Unitor8 MkII (2.04), and writing and restoring a
routing preset on an AMT8. Reading two MT4s (1.07) works; writing to an MT4 hasn't been tried yet,
nor has the original Unitor8 (Mk1, firmware 1.x). An MT4 that was just plugged in may not answer until another
emagic interface has been talked to; the app does that for you (see PROTOCOL.md §6). Timecode, click input and Patch Change are decoded but not
editable yet.

## Credits and license

Kurt Arnlund's research and Unitor8 preference pane, and jake9050's AMT8 editor, mapped much of this protocol
first; see [docs/RESEARCH.md](docs/RESEARCH.md). emagic's Unitor8 Control was written by Michael Haydn.

This is an independent project, not made by or affiliated with emagic, Apple or Logic. emagic, Unitor8, AMT8 and
MT4 are trademarks of their owners. No emagic software, firmware or documentation is included.

MIT licensed; see [LICENSE](LICENSE).
