# Changelog

Changes by version, newest first. The rules for keeping it are in `docs/DEVELOPING.md`.

## v1.0.0 — current

First version of Unitor Control and the published protocol.

### Fixed

- **An MT4 that had just been plugged in looked dead.** It receives requests (its light blinks) but its replies
  don't reach the Mac until another emagic interface has been talked to, which looks like a quirk of Apple's
  emagic driver. When an interface doesn't answer, Unitor Control and `unitor` now send a version request (a
  read) to the other connected emagic interfaces and ask again. An MT4 that is the only emagic interface
  connected can't be woken this way yet.

Found by an independent review before release; none of these reached a box during testing.

- **A message built by hand could skip the guards.** The forbidden-command and protected-byte checks lived in the
  codec's builders only. They are now one check (`Guard.check`) that every transport also runs just before
  sending, so nothing that breaks PROTOCOL.md §8 can leave the Mac, however it was assembled.
- **Writes addressed to every box.** A patch or setup write to box `7F` (all boxes) was possible; it's refused.
- **`unitor-sx` sent anything.** The research tool sent whatever hex it was given, and a typo was silently
  dropped from the message. It now parses strictly and passes every message through the same guard, with no
  override; if one message is refused, none are sent.
- **The backup could be stale or incomplete.** The automatic backup was the last read, which could be old or
  missing presets. Now each write first reads the whole interface fresh, saves that, and refuses to write if any
  box didn't answer in full.
- **Restore could write bytes the app doesn't edit.** It now needs a backup of the same model with the same box
  ID tag, and writes only routing presets, the Computer/Patch Mode filters and LED levels, where they differ.
- **MT4 presets could change routes it doesn't have.** Edits and paste on an MT4 now keep the box's own value in
  the bits for inputs 3–8 and outputs 5–8, and the planner refuses a draft that would change them.
- **Edits were cleared even if writing failed.** Only changes that were written and read back are removed from
  the draft; the rest stay for another try. The interface is always re-read after a write, even a failed one.
- **Replies from two ports could mix.** SysEx is now reassembled per source, real-time bytes inside a SysEx are
  skipped, and any other status byte drops the broken message instead of gluing it to the next.
- **Opening an interface twice cut off the first connection.** The Core MIDI hub now shares one transport per
  interface, and closing one never disconnects a newer one.
- **Two untagged interfaces with the same name shared a backup folder.** The folder is now the box ID tag, or the
  name plus Core MIDI unique ID.
- **Actions while a review was open.** Read, recall, restore and write are disabled while a review sheet is up
  or something is running.

### New

- **Unitor Control**, a SwiftUI app for macOS 14+: finds emagic interfaces through Apple's driver, reads every box
  (including RS-422 chains), and edits Patch Mode routing presets (32 per box, as a matrix), per-port filters for
  Computer and Patch Mode, and LED brightness. Shows model, firmware, box ID tag, active preset, Patch Change and
  the Unitor8's timecode mode. Recalls presets. Saves and restores `.syx` backups.
- **Safe writing:** edits are a draft; a review lists every change; a backup of the interface is saved
  automatically before writing; each write is checked against the box first and read back after, stopping at the
  first problem.
- **A demo interface** (a simulated AMT8 with a Unitor8 behind it), so the app can be tried without hardware.
- **UnitorKit**, the Swift library behind the app: protocol codec, guards, reader, planner, backups, Core MIDI
  transport and a simulated interface. 43 tests, using byte sequences captured from real units.
- **Command-line tools:** `unitor` (list, read, backup, tags; read-only), `unitor-probe` and `unitor-sx` (guarded).
- **Box ID tags:** `unitor tags` lists every connected box's tag (or says when it couldn't be read); `unitor tag`
  gives an untagged box its first tag. The dry run shows the interface, its whole chain, the bytes and a confirm
  code; `--write` needs the reviewed tag and that code, and refuses if the box or anything on the connection
  changed. Every box on the connection is backed up before and compared byte for byte after, and each write is
  recorded in an add-only ledger (`Backups/tags.jsonl`) that also keeps new tags unique. The guard still refuses
  every other write to the tag bytes; the one exception is a permit the library issues only for a first tag on an
  empty, verified box, re-checked on the connection just before sending. Procedure in docs/TAGGING.md.
- **Restoring the backup taken just before a box was tagged** is allowed for that box only, as the ledger
  records it; any other untagged backup is still refused on a tagged box.
- **`unitor backup` refuses an incomplete read** unless given `--allow-incomplete`.
- **A universal app** (Apple silicon and Intel), signed ad hoc; the README explains opening it the first time on
  macOS 15.
- **The protocol, published:** [docs/PROTOCOL.md](docs/PROTOCOL.md), with how it was recovered in
  [docs/RESEARCH.md](docs/RESEARCH.md).

### Verified

- `swift test`: 28 tests pass, including the guard against hand-built messages, per-source reassembly, MT4
  masking, incomplete reads and restore scope.
- Reading on real hardware with the new code: an AMT8 (2.04, two units), a Unitor8 MkII (2.04); all 32 presets,
  setup sections, filters, Patch Change, LED levels and box tags read correctly.
- The app's edit → review → write → verify → re-read cycle and a restore plan, on the demo interface, checked on
  screen.
- After the review fixes: the universal app's write (fresh backup named by box tag, verified write, draft
  cleared) and a one-change restore plan, on the demo interface, checked on screen; a full read-only read of an
  AMT8 2.04 (presets, filters, Patch Change, LEDs) with the new reader.
- **Writing to real hardware with the app (AMT8 2.04):** one route changed in preset 32 (review, automatic backup,
  check, write, read back), confirmed by a separate read that only that byte changed; then restored from the
  automatic backup the same way. Afterwards a fresh backup of the box was byte-identical to one taken before the
  test.
- Reading two MT4s (firmware 1.07, one tagged, one not) in full with the new code, after waking the driver as
  above; reproduced three times by replugging an MT4. With the fix, a freshly replugged MT4 that ignored a direct
  version request was read in full by `unitor read` in about 3 seconds.
- `unitor tag` on real hardware: an untagged MT4 (1.07) got tag `MF8390CD`; the read-back showed only the 8 tag
  bytes changed, and the ledger recorded the attempt and the verified result (2026-12-02).
- Not yet verified: writing settings to an MT4; waking an MT4 when no other emagic interface is connected; a Unitor8 Mk1; filter and LED writes on real hardware (tested against the simulation only).
