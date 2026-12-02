# How the protocol was recovered

The specification is [PROTOCOL.md](PROTOCOL.md). This page is its provenance: the question, the sources, the
method, and what each source contributed. The work was done in September 2026 on an AMT8, a Unitor8 MkII and an
MT4, for interoperability: to configure hardware its owners have, now that the only configuration software runs
on Mac OS 9, PowerPC Macs or Windows 2000.

## The starting question

emagic's interfaces still pass MIDI on current macOS because Apple ships `EmagicUSBMIDIDriver.plugin`
(a Logic heritage, driver owner `com.apple.unitorMIDIDriver`). Every configuration app died with OS 9 and
PowerPC. Could the driver be reverse engineered and the control panel ported?

**The driver doesn't need touching.** Apple's plugin is a transport shim built on Apple's `USBVendorMIDIDriver`
sample: raw MIDI with `F5 nn` port switching on the wire (as the Linux driver, `sound/usb/midi.c`, also shows).
All configuration is **in-band SysEx** (`F0 00 20 31 64 …`), which the driver passes both ways. A new control
panel is an ordinary Core MIDI program. The first proof was every box answering the version request.

## Sources

| Source | What it is | What it contributed |
| --- | --- | --- |
| Linux kernel, `sound/usb/midi.c` | The ALSA driver's emagic support | Wire format, USB product IDs (0x0001 Unitor8/AMT8, 0x0003 MT4), the version (`0B`) and patch recall (`10`) commands |
| Kurt Arnlund's notes on potm.org (2009–2016) | Research for his third-party Unitor8 preference pane | Command catalogue (scan, patch request, setup request and write), the address byte `0rbbbggg`, LED bytes |
| Kurt Arnlund's Unitor8 preference pane 1.0.1 (statically analysed) | x86-64 Objective-C | Filter bit order, the Program Change byte, the active preset, click configuration via `0D` |
| Kurt Arnlund's U8Filters (2012) | A filter `.syx` generator | The S&S live-filter messages `02 08` / `02 09` |
| jake9050's AMT8 editor (a Ctrlr panel, GPLv3) | A standalone routing editor | Patch write `11`, the factory routing bytes, the write-then-reread pattern |
| emagic Unitor8 Control 3.0 for Windows (2002) | emagic's own configuration app | **The definitive source:** every command the app sends, section numbers and sizes, the editor and parameter tables that name every field of every section including timecode, the S&S timing message, and the hazards |
| emagic Unitor8 Control 3.0.4 for OS 9 and 3.1.0 for OS X (PowerPC) | emagic's apps, with release notes | That the MT4 has a Global Setup; the warning that initialising Global Setup breaks cable 0 and the AMT8 |
| The Unitor8 Mk1 firmware 1.3.1 update (a MIDI file of SysEx) | A firmware updater | The firmware path (`0F` → `0C 31` → 64 × `7D` → `7F`), which became the never-send list |
| The emagic manuals (Unitor8 MkII / AMT8, MT4) | User documentation | Feature list, factory defaults, the meaning of every setting |
| The hardware itself | AMT8 2.04, Unitor8 MkII 2.04, MT4 1.07 | Confirmation of everything tagged **[HW]** in the spec |

None of emagic's software, manuals or firmware is included in this repository. Nor are the analysis
working files (disassembly listings and the like); the findings are stated in PROTOCOL.md.

## Method

1. **Probe first.** Read-only requests (version, patch request, setup request), sent with the small Core MIDI
   tools that are now `unitor-probe` and `unitor-sx`; replies captured as backups.
2. **Decode against the sources.** Every fact in PROTOCOL.md carries a tag saying where it came from
   (**[HW]** hardware, **[W]** Windows app, **[K]** Kurt, **[D]** documentation, **[I]** inferred).
3. **Static analysis of emagic's Windows app** (PE32, unoptimised): an annotated disassembly, cross-references
   and a call-site finder located every message the app builds; its editor records and compressed parameter-name
   dictionary gave the names and encodings of every setup field.
4. **Writes only after the command set was known,** with a backup first and a read-back after. Unknown command
   bytes were never tried blindly: some write EEPROM or start a firmware update.

## Findings, in the order they landed

- Requests address **`box << 3` only**: the model bits appear only in replies (the AMT8 ignored `01`).
- The patch format matches the manual's factory default; the first write (`11`, AMT8 patch 2) round-tripped.
- The Windows app gave the complete command list, including `0D` (live click configuration) and `0E` (sent on
  quit; panic).
- Section map: 00 Global, 01 Computer Mode, 02 Patch Mode, 03 Click Input, and **04 MT4 Global at offset 0x40**
  (reads at offset 0 are ignored; found in the editor tables, confirmed on hardware: the MT4's Patch Change
  byte read `9F`).
- Filter bit order (Kurt's) settled by the factory value `0x24` = Active Sensing + System Reset.
- Timecode fields 0x12–0x27 fully named from the editor tables; the start time and "stripe" exist only in the
  app, inside its S&S timing message.
- An optional **box ID tag** in unused, factory-zero bytes gives each box a stable identity across USB ports
  (PROTOCOL.md §7b). Tags written to all three units survived a power cycle.
- Right after power-on the MT4 briefly ignores EEPROM version requests, so software retries box 0.

## Open questions

These don't block anything Unitor Control does; they're listed in [CONTROL-PANEL.md](CONTROL-PANEL.md):

- What the factory Patch Change value `FF` means: "on, In 8, channel 16", or "off".
- Global bytes 0x09–0x0E (`43 44 45 46 41 42`) and 0x1F: unnamed; never written.
- VITC hysteresis units; spare bits in 0x12, 0x23 and 0x26 bit 0.
- The MT4 Global layout beyond 0x41, including the tail 0x7D–0x7F (`03 47 10`).
- The bit order of the S&S live-filter messages `02 08` / `02 09`.
- The Unitor8 Mk1 (firmware 1.x) hasn't been probed; chained over RS-422 it should answer as box 1 of its chain.

## Credits

Kurt Arnlund's notes and preference pane were the first public map of this protocol; jake9050's AMT8 editor
showed the patch write. Michael Haydn wrote emagic's Unitor8 Control. Thanks to them, and to Apple for still
shipping the driver.
