# Recreating Unitor8 Control

emagic's **Unitor8 Control** configured the Unitor8, Unitor8 MkII, AMT8 and MT4. It runs on Mac OS 9, PowerPC
Macs and old Windows. **Unitor Control** is its modern replacement for macOS. This page maps every page of the old
app to the protocol ([PROTOCOL.md](PROTOCOL.md)) and to what Unitor Control does today.

| Page in Unitor8 Control | Protocol | Unitor Control | Notes |
| --- | --- | --- | --- |
| Device scan and chain view | `0B` per box; addr `box<<3` | ✅ lists interfaces, reads each box on an RS-422 chain | Interfaces are found by Apple's emagic driver, whatever their ports are called |
| **Patches**: 32 routing presets, inputs × outputs | `12` read, `11` write | ✅ edit, review, write and verify | The heart of the app. MT4 = 2 inputs × 4 outputs |
| Patch recall | `10 00 7F <n>` | ✅ with a confirmation | Transient: switches every box on the interface |
| **Computer Mode Setup**: per-port in/out filters | section 01, bytes 00–0F | ✅ edit, review, write and verify | 7 classes; clock and transport share one bit |
| **Patch Mode Setup**: filters, Patch Change | section 02 (00–0F, 0x11) | ✅ filters · 📖 Patch Change shown, not editable | The meaning of the factory `FF` is unverified |
| **Timecode**: LTC/VITC, frame rate, freewheel, burn-in, MTC out | section 01/02 0x12–0x27 and S&S `02 0D` | 📖 mode and frame rate shown | Unitor8 only. Writes need the S&S message builder |
| **Click Input Setup**: tip/ring, phases | section 03 and `0D` | 📖 decoded, not shown | Unitor8 only |
| **Global Setup**: LED brightness | section 00 bytes 07/08 | ✅ edit, review, write and verify | No other Global byte is ever written |
| **MT4 Global Setup** | section 04 @0x40 | 📖 Patch Change shown | The rest of the layout is unknown |
| Save and load to file | raw replies | ✅ backups as `.syx`; restore writes only what differs | A backup is taken automatically before every write |
| Firmware update | `0F 0C 7D 7F` | ⛔ never | Updates erase EEPROM; firmware files aren't distributed |
| *(new)* Box ID tag | section 01 0x30 / MT4 04 0x60 | ✅ shown, never written | See PROTOCOL.md §7b |

✅ working · 📖 decoded, not editable yet · ⛔ deliberately not supported

## How Unitor Control writes

1. **Edit, review, then write.** Clicks change a draft. Nothing reaches a box until **Review** has listed every
   change (with the bytes, if you want them) and you've confirmed **Write**.
2. **Backup first.** Before every write the whole interface is read fresh and saved to
   `~/Library/Application Support/Unitor Control/Backups/<folder>/`, where the folder is the box ID tag, or the
   interface's name and Core MIDI unique ID if it has none. If any box doesn't answer in full, nothing is written.
3. **Check, write, read back.** For each change the box is read again; if it no longer holds what was shown (the
   front panel, another app), writing stops. After each write the value is read back; a mismatch stops the rest.
4. **Guards.** The forbidden commands, writes to every box at once, the Global and MT4 tail bytes and the box ID
   tag can't be written: the library refuses to build those messages, and every transport checks each message
   again just before sending it (PROTOCOL.md §8).
5. **Restore covers what the editor edits.** A restore needs a backup of the same model with the same box ID
   tag, and writes only routing presets, the Computer and Patch Mode filters (section 01/02 bytes 00–0F) and the
   LED levels, where they differ. The timecode, click and other bytes in a backup are kept for reference but not
   written back.
6. **MT4 presets** are shown as its 2 inputs × 4 outputs; the bits for inputs and outputs it doesn't have are left
   as the box holds them.

## Roadmap

1. Patch Change (Program Change preset select): add editing once the factory `FF` is understood.
2. Timecode and click pages for the Unitor8 (needs the S&S message builder; verify LTC output first).
3. A diff view of a backup against the box.
4. Read a Unitor8 Mk1 (firmware 1.x) on an RS-422 chain.
5. The remaining open protocol questions in [RESEARCH.md](RESEARCH.md).
