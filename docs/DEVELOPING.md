# Developing Unitor Control

## Layout

```
Sources/UnitorKit/          the library: no UI
  Protocol.swift            framing, nibbles, commands, models, sections, filters, tags, guards
  Transport.swift           SysExTransport, reply matching, the reply inbox
  CoreMIDITransport.swift   finding emagic devices in Core MIDI; sending and receiving
  Reader.swift              BoxState; reading every box on an interface
  Planner.swift             Draft → planned writes; apply (check, write, read back); restore planning
  Backup.swift              .syx backups; BackupStore (where the app and CLI keep them)
  Tagging.swift             a box's first ID tag: plan, the guard's one permit, write, verify
  SimulatedInterface.swift  a pretend interface for tests and the app's demo
Sources/UnitorControl/      the SwiftUI app
Sources/unitor/             command line: read-only, except `tag --write` (docs/TAGGING.md)
Sources/unitor-probe, unitor-sx/   research tools (plain Core MIDI; unitor-sx checks every message with Guard)
Tests/UnitorKitTests/       protocol tests on hardware-captured bytes; read/write/restore against the simulation
docs/                       PROTOCOL (the spec), TAGGING, RESEARCH, CONTROL-PANEL, this file
scripts/make-app.sh         builds dist/Unitor Control.app (universal) and a zip
```

## Build and test

```sh
swift build
swift test
swift run UnitorControl                     # UNITOR_DEMO_ONLY=1 hides real hardware
swift run unitor list
scripts/make-app.sh <version>
```

`swift test` must pass before anything is committed. The tests never touch hardware.

## Rules for changes

- **Read [PROTOCOL.md](PROTOCOL.md) §8 first.** The forbidden commands (`05 0C 0F 7D 7F`), the Global bytes other
  than 07/08, the MT4 Global tail 0x7D–0x7F and the box ID tag must stay unwritable. The rules live in one place,
  `Guard` in Protocol.swift, and are applied by `Codec` (refuses to build), `Planner.isProtected` (refuses to
  plan) and every transport's `send` (`CoreMIDITransport`, `SimulatedInterface`; refuses to send). Keep all
  three; a new transport must call `Guard.check` before sending.
- The only exception is a box's first ID tag: `Tagging.plan` checks the box (read in full, verified model and
  firmware, tag bytes all zero) and issues a `Guard.Permit` for that one exact message, which a transport's
  `send(_:permit:)` accepts. Don't add other permits or other ways to make one.
- Every write goes through `Planner.apply`: check the box still holds what was read, write, read back.
- The app takes a fresh, complete read as the backup before every write, and refuses to write if it can't;
  don't add a write path that skips it.
- New protocol facts go into PROTOCOL.md with a confidence tag, and into the tests with the captured bytes.
- Testing on hardware: reads are harmless. Writes go to EEPROM: back up first, write one thing, read it back.

## Releasing

1. Move `## Unreleased` in `CHANGELOG.md` to `## v<version> — current` and drop `— current` from the previous one.
2. `swift test`, then try the built app on real hardware: read, edit, write, restore.
3. `scripts/make-app.sh <version>` builds `dist/Unitor Control.app` and `dist/Unitor-Control-<version>.zip`.
4. Commit, tag `v<version>`, push, and attach the zip to a GitHub release.

## Keeping the changelog

- New entries under `## Unreleased`, in the same commit as the change.
- One bullet per change: a short bold phrase, the effect for the user, technical detail if it matters later.
- Group a release under Fixed (first, saying what went wrong before), New, Changed, Compatibility (backups,
  protocol), Documentation, and Verified (tests, on which hardware).
