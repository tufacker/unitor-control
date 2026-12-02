# Notes for Claude

Unitor Control: a SwiftUI app and Swift library (`UnitorKit`) that configure emagic's Unitor8, Unitor8 MkII, AMT8
and MT4 MIDI interfaces over SysEx, plus the published protocol. Start with `README.md`, then `docs/PROTOCOL.md`
and `docs/DEVELOPING.md`. If a private `CLAUDE_HANDOFF.md` exists in this folder, read it first: it has the
owner's standing rules and the current state.

## Working rules

- `swift test` must pass. Tests use the simulated interface; they never touch hardware.
- Read `docs/PROTOCOL.md` §8 before changing anything that sends. Keep the three guards (`Codec`,
  `Planner.isProtected`, `CoreMIDITransport.send`) and the backup-before-write in the app.
- Reading real boxes is harmless and allowed. **Writing to real hardware needs the owner's go for that box,
  every time**, after a backup, one change at a time, read back afterwards.
- Never send a firmware file or the commands `05 0C 0F 7D 7F`; never overwrite a box ID tag.
- A **first** tag on an untagged box is written only with `unitor tag`, following `docs/TAGGING.md` step by step:
  dry run, show the owner, their go for that box, then the exact `--write` command the dry run printed (tag and
  confirm code). Never by other means.
- `research/` and `archive/` are private (git-ignored): emagic's software, manuals and firmware, analysis
  working files, hardware logs and box backups. Nothing from them goes into tracked files except findings
  written in our own words in `docs/`.
- UI changes count as done only when seen on screen (the demo interface is fine for most).
- Commit, push or publish only when the owner says so.

## Keep the changelog current

Every change a user could notice, or a maintainer needs to know, gets a `CHANGELOG.md` entry in the same commit,
under `## Unreleased`: a short bold phrase, the effect, technical detail if it matters. Group a release under
Fixed (first), New, Changed, Compatibility, Documentation and Verified. Say what was verified and on which
hardware. At a release, rename `## Unreleased` to `## v<version> — current`.
