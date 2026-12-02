# Box ID tags

emagic interfaces have no serial number, and macOS names each one after the USB port it's plugged into, not
after the box: swap two MT4s between ports and Audio MIDI Setup can't tell. A **box ID tag** fixes that. It is
8 ASCII characters, `MF` and 6 hex digits (for example `MF06E88B`), stored in the box's own memory in bytes that
are empty from the factory and used by nothing else. Unitor Control shows it, names backup folders after it, and
only restores a backup to the box with the same tag.

Tags are a convention of this project, not part of emagic's protocol. Where they live and how they were verified
is in [PROTOCOL.md §7b](PROTOCOL.md#7b-optional-box-id-tag-a-convention-not-part-of-emagics-protocol).

| Model | Firmware verified | Where the tag goes |
|---|---|---|
| Unitor8 MkII | 2.04 | section 01 (Computer Mode Setup), bytes 30–37 |
| AMT8 | 2.04 | section 01 (Computer Mode Setup), bytes 30–37 |
| MT4 | 1.07 | section 04 (MT4 Global Setup), bytes 60–67 |

Other firmware (for example an original Unitor8 with 1.x) is refused until someone verifies it.

## The rules

- **A tag is written once and never changed.** The tool only writes to a box whose 8 tag bytes are all zero. A
  box that already has a tag, or anything else in those bytes, is refused.
- **It writes nothing else.** One 8-byte write, built by the library. Every other write to those bytes is
  refused by the same guard that protects the rest of the box, in the app and in every tool.
- **Backup first, read back after.** The box is read in full and saved before the write. Afterwards it's read in
  full again and compared byte for byte: the tag must be there and nothing else may have changed.
- **The box you reviewed.** The dry run prints a confirm code: a fingerprint of the interface (its Core MIDI ID
  and USB location), the box, the tag, and every byte read from every box on that connection. `--write` needs that
  code and refuses if a fresh read gives a different one: a different box on that port, or anything changed.
- **The whole chain is checked.** Every box on the USB connection must read in full before, and afterwards every
  one is compared: a neighbour that changed or stopped answering is a failure.
- **Unique.** A new tag is checked against every connected box, every tag ever written by this tool (the ledger)
  and every backup folder named after a tag.
- **On the record.** Each write adds lines to `~/Library/Application Support/Unitor Control/Backups/tags.jsonl`:
  one before sending, one after (verified or failed), with the tag, model, firmware, interface name, Core MIDI ID,
  USB location, port names, box and backup path. Lines are only ever added.
- **One box at a time, with the owner's go for that box.** Writing to hardware is the owner's call every time.
- Don't run `unitor` while Unitor Control is writing to an interface.

## Tagging a box

Everything below is read-only except the last step. Build the tools first with `swift build`; the commands are
`.build/debug/unitor`.

1. **See what's connected and which boxes need a tag.**

   ```
   unitor tags
   ```

   Each interface and box with its model, firmware and tag, or `untagged`. If a box doesn't appear, see
   [When a box doesn't answer](#when-a-box-doesnt-answer).

2. **Make sure you know which physical box you're about to tag.** The name in the list follows the USB port,
   not the box. If several identical boxes are connected, unplug the others or watch the box's activity light
   while you run `unitor read <name>`: its light blinks as it's read.

3. **Dry run.** Nothing is sent to the box:

   ```
   unitor tag "<interface name>"            # box 1 on that USB connection
   unitor tag "<interface name>" --box 2    # a box behind it on an RS-422 chain
   ```

   It reads every connected interface (for the tags in use), reads this one in full, and prints the interface's
   Core MIDI ID, USB location and ports, every box on the connection with its tag (`→` marks the target), the new
   tag, the exact bytes it would write, where the backup goes, the confirm code and the command to write it. Any
   refusal is printed with its reason and nothing more happens. A box shown as `tag not read` didn't return the
   section holding its tag; run it again.

4. **Get the owner's go**, showing them the dry run's output.

5. **Write**, with the exact command the dry run printed:

   ```
   unitor tag "<interface name>" --tag MFxxxxxx --confirm XXXXXXXX --write
   ```

   It reads everything again and repeats every check, refuses if the confirm code doesn't match, saves the
   backup, records the attempt in the ledger, checks the tag bytes are still empty, sends the one write, reads
   every box back in full and compares. It ends with `Verified: … now has tag MFxxxxxx, and nothing else on any
   box changed.`, or exits with an error that lists each difference and where the backup is.

6. **Label the box** with its tag, and run `unitor tags` again.

Backups are standard `.syx` files under `~/Library/Application Support/Unitor Control/Backups/`, in the folder
Unitor Control uses for that interface, so they appear in the app's Backups tab. The one taken before the write
goes in the interface's current folder; after a verified write, a fresh backup goes in the folder named after
box 1's tag.

## When a box doesn't answer

- **An MT4 that was just plugged in** receives requests (its light blinks) but its replies don't reach the Mac
  until another emagic interface has been talked to. The tools and the app do that automatically. If an MT4 is
  the only emagic interface connected, this can't help yet: connect a Unitor or AMT8 too.
- An interface marked `offline` in `unitor list` isn't connected.
- A box behind another on an RS-422 chain answers through the box it's connected to; give it `--box`.

## If something goes wrong

If the check after the write lists differences, stop and don't retry. The ledger has a `failed` line with
each difference, and the backup taken just before holds everything the boxes had. Unitor Control can restore
presets, filters and LED levels from it (Backups → Restore From File…): normally it refuses a backup whose tag
differs from the box's, but it accepts the backup the ledger recorded as taken just before this box got exactly
this tag. Other bytes aren't restored by the app, so report what differed before doing anything else. In the
hardware tests that established the tag locations, only the 8 tag bytes ever changed.
