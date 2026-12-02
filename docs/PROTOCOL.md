# emagic Unitor8 / AMT8 / MT4: the SysEx configuration protocol

How emagic's USB MIDI interfaces (Unitor8, Unitor8 MkII, AMT8, MT4) are configured over MIDI, recovered in 2026
for interoperability. This is the specification Unitor Control and `UnitorKit` implement
(`Sources/UnitorKit/Protocol.swift`). How each fact was found is in [RESEARCH.md](RESEARCH.md).

Confidence tags on every fact:
**[HW]** verified on real units (AMT8 2.04, Unitor8 MkII 2.04, MT4 1.07) · **[W]** read from emagic's Windows
Unitor8 Control 3.0 · **[K]** from Kurt Arnlund's notes and preference pane (2009–2016) · **[D]** from manuals and
web notes · **[I]** inferred.

> ⚠ Patch (`11`) and setup (`13`) writes go straight into the box's EEPROM. Some command bytes reprogram
> firmware. Read §8 before sending anything other than a request.

## 1. Transport
- Apple's `EmagicUSBMIDIDriver.plugin` (com.apple.unitorMIDIDriver) passes SysEx both ways through
  normal CoreMIDI endpoints. No custom driver needed. **[HW]**
- Send config messages to any destination of the box; replies arrive on the box's **Port 1 source**. **[HW]**
- Identify emagic endpoints by device `kMIDIPropertyDriverOwner == com.apple.unitorMIDIDriver`
  (endpoint names are user-renamed). **[HW]**
- On the wire (Linux driver): raw MIDI, `F5 nn` port select, `FF` pads. Irrelevant under CoreMIDI.

## 2. Framing
`F0 00 20 31 64 <cmd> 00 <addr> <payload…> F7` — emagic ID `00 20 31`, family `64`. **[W][K][HW]**
- **addr** = `0 r bbb ggg`: r = ROM(1)/EEPROM(0), bbb = box 0–7 in chain, ggg = model
  (0 Unitor8, 1 AMT8, 2 MT4). **Requests: send `box<<3`** (model bits ignored/unsafe); replies carry model bits.
  `7F` = all boxes. **[W][K][HW]**
- **Nibblizing:** every data byte → `hi-nibble, lo-nibble`. **[W][K][HW]**
- **Length fields are `count − 1`.** **[W][HW]** (Kurt's full-section write sends 63 bytes with `3D` — his bug.)
- No checksums. **[D][W]**

## 3. Commands
| cmd | layout (after `00 <addr>`) | reply | status |
|---|---|---|---|
| 03 | (addr `7F`) | `04 00 40` | scan **[D][W][K]** |
| 0B | — | `7B 00 <addr\|model> <3 ASCII digits>` e.g. "204" = 2.04 | version **[HW]** |
| 10 | (addr `7F`) `<patch 00–1F>` or `40` = last stored | — | select patch / enter Patch Mode **[D][W][K]** |
| 11 | `<patch> 00 <8 bytes × nibbles>` | — | write routing patch (EEPROM) **[HW]** |
| 12 | `<patch>` | `7A 00 <addr> <patch> 00 <16 nibbles>` | read routing patch **[HW]** |
| 13 | `<section> <offset> <len−1> <len bytes × nibbles>` | — | write setup range **[W][K]** |
| 14 | `<section> <offset> <len−1>` | `79 00 <addr> <section[\|40]> <offset> <len−1> <nibbles>` | read setup range **[HW]** |
| 0D | `<mode> <hold>` + 4 × 16-byte edges | — | click input (Tip/Ring) config **[W][K]** |
| 0E | (addr `7F`) | — | panic / sent on app quit **[W][K]** |
| 05 | — | — | change box number — **never sent by either app; do not use** **[K]** |
| 0C, 0F, 7D, 7F | firmware / EEPROM programming | — | **NEVER SEND** **[W]** |

## 4. Routing patch (32 per box, 8 data bytes) **[HW]**
Byte *o* (o = 0–7) = sources feeding **Output o+1**: bit *i* set ⇒ **Input i+1** routed.
(On the wire each byte is two nibbles: hi = inputs 5–8, lo = inputs 1–4.)
Factory default (each In → all Outs except same number): `FE FD FB F7 EF DF BF 7F`
(nibbles `0F 0E 0F 0D 0F 0B 0F 07 0E 0F 0D 0F 0B 0F 07 0F`). MT4 uses outputs 1–4 only.
Routing to boxes further down a chain uses the same message with that box's addr **[I]** (manual: patches merge across chain).

## 5. Setup sections (`13` / `14`)
| sect | name | size | readable |
|---|---|---|---|
| 00 | Global | 32 B | ✓ U8/AMT8 **[HW]** |
| 01 | Computer Mode Setup | 64 B | ✓ **[HW]** |
| 02 | Patch Mode Setup | 64 B | ✓ **[HW]** |
| 03 | Click Input Setup | 65 B | ✓ (reply section byte `43`) **[HW]** |
| 04 | MT4 Global Setup | 64 B at offset 0x40 | ✓ **[W][HW]** |

### 5.1 Section 01 / 02 layout (01 = Computer Mode, 02 = Patch Mode — same layout)
Source: emagic's editor records and parameter-name table **[W]**, Kurt **[K]**.
| off | field | encoding |
|---|---|---|
| 00–07 | Input filter, ports 1–8 | filter byte (below) |
| 08–0F | Output filter, ports 1–8 | filter byte |
| 10 | active preset | `preset << 3` [K] |
| 11 | Patch Change (Program Change select, Patch Mode) | bit7 on, bits6–4 input 0–7, bits3–0 channel 0–15 |
| 12 | SMPTE mode | OFF = bit0 clear · LTC-SMPTE `01` · LTC-EBU `05` · VITC `11`; +`20` Refresh, +`08` Video Thru |
| 13 | frame rate (bits2–0) | 0=24 · 1=25 · 2=29.97 drop · 3=30 nd · 6=30 drop · 7=29.97 nd (6/7 need fw ≥1.21) |
| 14, 15 | VITC read line 1 / 2 | 0 = off, 6–36 line, `25` = Scan |
| 16, 17 | VITC write line 1 / 2 | 6–36 (line 2: 0 = off). Factory 12 / 14 |
| 18 | LTC output level (bits3–0) | index, 3 dB steps +9…−24 dBu; 3 = −6 dBu (factory) |
| 19 | Enable MTC Out | bit i = MIDI Out i+1 |
| 20 | LTC freewheel | ×2 frames |
| 21 | VITC hysteresis | (not in UI; units unknown) |
| 22 | VITC freewheel | ×2 frames |
| 23 | video standard / burn-in border | bits1–0 PAL 0 / Auto 1 / NTSC 2; bits5–4 border white/grey/dark/black |
| 24, 25 | burn-in window X / Y | X = value+0x20 (+0x0D if ≥0x73); Y = value+0x10 |
| 26 | burn-in size / colour | bit3 size, bits2–1 colour (bit0 unknown) |
| 27 | Full Frame Message | bits7–6: off / every 2 / 10 / 30 frames |
| 28–3F | unused | 0 |
Changes to 0x12, 0x13, 0x18, 0x19 are delivered via the S&S timing message (§7), not `13`.
Start time and "Stripe" live only in the app (its record bytes 0x40–0x48), sent inside the S&S message.

**Filter byte** (1 = filtered): bit0 MTC · bit1 SysEx · bit2 Active Sensing · bit3 Tune Request ·
bit4 Realtime · bit5 System Reset · bit6 Song Select. Factory `0x24` = Active Sensing + System Reset. **[K]** (+ factory value is consistent)

### 5.2 Section 00 (Global)
| off | field | notes |
|---|---|---|
| 00 | SysEx input buffer size (Computer Mode) | [W] |
| 01 | SysEx input buffer size (Patch Mode) | [W] |
| 02 | max AMT buffer size | [W] |
| 03–06 | AMT start/stop command + data (`F5 47` / `F5 48`) | [W] — the F5 port-select protocol! never touch |
| 07 | I/O LED brightness | one-hot: 0 off, level n = `1<<(n−1)` |
| 08 | RS/USB LED brightness | same |
| 09–0E | `43 44 45 46 41 42` — unnamed, no code use | never touch |
| 1F | 00 Unitor8 / 1A AMT8 — unnamed | never touch |
⚠ emagic release notes: *initialising* Global Setup breaks cable-0 (all outputs) and AMT8 operation.
Only ever write offsets 07/08 individually.

### 5.3 Section 03 / cmd 0D (Click input, Unitor8 only)
Byte 0: bit0 input type (0 Footswitch / 1 Signal), bits7–1 analog hold-off. Tip phases 1–4 at 0x01/0x09/0x11/0x19,
Ring phases at 0x21/0x29/0x31/0x39, 8 bytes each: `<mode|count>` + 7 MIDI bytes.
Mode: MIDI / Panic / Patch Down / Patch Up (last two need fw ≥1.27). Phases = press, release, 2nd press, 2nd release;
Signal mode uses phase 1 only. Live update via `0D` (mode `00` ring / `40` tip-switch / `60` tip-analog). **[W][K][D]**

## 6. MT4
Answers `0B` (model 2, fw 1.07) and `12` (4 outputs) **[HW]**. MT4 Global Setup = section **04 at offset 0x40**,
length 0x40: `14 00 <box<<3> 04 40 3F` works **[HW]** (reads at offset 0 are ignored). 0x41 = Patch Change
(same encoding as 5.1 0x11) **[W][HW]**; rest of the 64 bytes unnamed (our unit: `00 9F 00… 34 71`).

## 7. S&S Research family (`F0 00 00 33 02 …`) — timing chip / live filters
- `02 0D <box<<3> <flags> …` SMPTE/timing configuration, built from section 01/02 bytes 0x12–0x19,
  0x23–0x26 plus a start time held only in the app (default 23:59:59:23 end). **[W]**
- The full byte layout of the `02 0D` message (timecode and burn-in variants) is decoded but not yet verified on hardware; it isn't needed for anything Unitor Control writes.
- `02 08 <port> <bits>` / `02 09 <port> <bits>` live input/output filter (U8Filters, 2012). Bit order unverified
  here — prefer writing section 01/02 filter bytes. **[K-U8Filters]**

## 7b. Optional box ID tag (a convention, not part of emagic's protocol)
emagic boxes have no serial number, and Core MIDI endpoint IDs and USB locations change when USB ports are
rearranged. A stable identity can be stored as an 8-byte ASCII tag `"MF" + 6 hex digits` at **section 01
(Computer Mode) offsets 0x30–0x37**: zero from the factory and beyond the last known parameter (0x27). It is
written with an ordinary `13` setup write (`13 00 00 01 30 07 <16 nibbles>`); on an AMT8 (`MF06E88B`) and a
Unitor8 MkII (`MF9662E8`) only those 8 bytes changed and the boxes were healthy afterwards; timecode bytes
0x12–0x27 unchanged **[HW]**. Unitor Control reads and shows a tag and never writes one; `unitor tag` writes a first tag to a box whose tag bytes
are empty, and never overwrites one (procedure: [TAGGING.md](TAGGING.md)).
**MT4:** section 04 is the Unitor layout shifted +0x30 (0x40 active preset ↔ 0x10, 0x41 Patch Change ↔ 0x11);
only 0x41 and 0x7D–0x7F (`03 47 10`, unknown — never touch) are non-zero. Tag at **section 04 offsets 0x60–0x67**
(↔ the Unitors' 0x30–0x37): MT4 fw 1.07 → `MF260CF9`, only those bytes changed, all 32 patches unchanged **[HW]**.
Evidence that 0x60–0x67 is unused is weaker than on the Unitors (only one MT4 field is defined) → confirm with a
power-cycle re-read.
**MT4 stuck after plugging in (macOS, Apple's emagic driver 3.0) [HW]:** after an MT4 is plugged in, it receives
requests (its activity light blinks) but no reply reaches Core MIDI — not version, ROM version, patch or setup
reads — for minutes, while MIDI from the Mac to its outputs plays normally. As soon as a version request is sent to
another emagic interface (an AMT8), the MT4's replies arrive and keep arriving. Reproduced three times on two MT4s
(2026-12-02), on two different USB hubs; notes sent to the MT4 from Live did not release it. The cause looks like
the driver, not the box. Software should, when box 0 doesn't answer, query the other emagic interfaces and ask
again (Unitor Control does). Untested: whether another MT4 can do the waking, and what helps when an MT4 is the only
emagic interface connected.
**Power-cycle check:** all three tags survived (AMT8, Unitor8 MkII, MT4); settings unchanged. Right after power-on
the MT4 ignored EEPROM version requests (`0B 00 00`) for a short while while still answering ROM version and patch
requests, so software should retry box 0 a few times **[HW]**.

## 8. Safety rules for any tool
1. Back up (all patches and readable sections) before the first write to a box.
2. Read back after every write; restore from the backup on a mismatch.
3. Never send `05`, `0C`, `0F`, `7D`, `7F`; never write section 00 except offsets 07/08 (03–06 hold the F5
   port-select protocol bytes); never touch the MT4 Global tail 0x7D–0x7F; never send a firmware update file.
4. Requests use `box<<3` only.
5. Don't overwrite another tool's box ID tag.

Unitor Control enforces all of these in `UnitorKit`. One check, `Guard.check`, runs on every finished message:
in the codec's builders, in every transport just before sending (so a message assembled by hand is stopped too),
and in the `unitor-sx` research tool. It allows only the commands this library uses (`03 0B 0E 10 11 12 13 14`),
refuses patch and setup writes addressed to every box (`7F`) or with bits outside `box<<3`, checks that each
write's length field matches its data and stays inside its section, and refuses the protected bytes above and the
box ID tag. On top of that the planner refuses to plan a protected byte, and the app takes a fresh, complete read
of the interface as its backup before every write, checks that the box still holds what was shown, and reads back
after each write.
