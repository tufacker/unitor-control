// unitor — command line for emagic interfaces.
//
//   unitor list                         every emagic interface Core MIDI knows
//   unitor read <n|name>                read every box on interface n (from `list`) and print it
//   unitor backup <n|name> <file>       read and save a .syx backup (refuses an incomplete read)
//   unitor tags                         the ID tag of every box on every connected interface
//   unitor tag <n|name> [--box N]       dry run: plan an untagged box's first ID tag (docs/TAGGING.md)
//   unitor tag … --tag MF… --confirm CODE --write
//                                       write it, after the owner's go
//
// Everything is read-only except `tag --write`, which writes one thing: 8 bytes holding a first ID tag, to a
// box whose tag bytes are empty. It backs the box up first and reads it back afterwards. A tag that's already
// there is never changed. Editing and restoring settings are done in the Unitor Control app.

import Foundation
import UnitorKit

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
func note(_ s: String) { FileHandle.standardError.write(Data(("  " + s + "\n").utf8)) }

var args = Array(CommandLine.arguments.dropFirst())
let hub = CoreMIDIHub.shared
do { try hub.start() } catch { fail("\(error)") }
let devices = hub.devices()

func pick(_ s: String) -> EmagicDevice {
    let d: EmagicDevice
    let named = devices.filter { $0.name == s }
    if named.count > 1 { fail("More than one interface is called \(s); use its number from `unitor list`.") }
    if let found = named.first { d = found }
    else if let n = Int(s), devices.indices.contains(n - 1) { d = devices[n - 1] }
    else { fail("No interface \(s). Run `unitor list`.") }
    if d.offline { fail("\(d.name) is offline (not connected).") }
    return d
}

func read(_ d: EmagicDevice, tagsOnly: Bool = false, quiet: Bool = false) throws -> [BoxState] {
    let t = try hub.open(d)
    return try Reader.readDevice(t, wake: { hub.wakeDriver(except: d) }, tagsOnly: tagsOnly) { if !quiet { note($0) } }
}

/// Removes `--name value` from args and returns the value.
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    guard args.indices.contains(i + 1) else { fail("\(name) needs a value") }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

func describe(_ boxes: [BoxState], _ d: EmagicDevice) {
    print("\(d.name)")
    for b in boxes {
        print("  Box \(b.box + 1): \(b.model.rawValue), firmware \(b.version.firmware)\(b.tag.map { ", tag \($0)" } ?? ", untagged")")
        if let p = b.activePreset { print("    Active preset: \(p)") }
        let factory = b.patches.filter { Array($0.value.prefix(b.model.outputs)) == Array(Emagic.factoryPatch.prefix(b.model.outputs)) }.count
        print("    Presets read: \(b.patches.count) of 32 (\(factory) factory routing)")
        for n in b.patches.keys.sorted() where b.patches[n]! != Emagic.factoryPatch {
            let outs = (1...b.model.outputs).map { o -> String in
                let ins = Routing.inputs(of: b.patches[n]!, output: o)
                return "\(o)←" + (ins.isEmpty ? "-" : ins.map(String.init).joined(separator: ","))
            }
            print(String(format: "    Preset %2d: ", n + 1) + outs.joined(separator: "  "))
        }
        if b.model.hasFilters {
            for (s, name) in [(UInt8(1), "Computer"), (2, "Standalone")] {
                let custom = (1...8).flatMap { j in [false, true].compactMap { out -> String? in
                    guard let f = b.filter(section: s, jack: j, output: out), f != Emagic.factoryFilter else { return nil }
                    return "\(out ? "Out" : "In") \(j): " + FilterClass.decode(f).map(\.label).sorted().joined(separator: ", ")
                } }
                print("    \(name) filters: " + (custom.isEmpty ? "factory on every port" : custom.joined(separator: "; ")))
            }
        }
        if let pc = b.programChangeSelect {
            print("    Patch Change: " + (pc.isFactory ? "factory (FF)" : pc.enabled ? "In \(pc.input), channel \(pc.channel)" : "off"))
        }
        if let led = b.ledLevels { print("    LEDs: I/O \(led.io.map(String.init) ?? "?"), USB \(led.usb.map(String.init) ?? "?")") }
    }
}

/// Tags on every connected interface, by interface. Interfaces that don't answer are listed as such.
func allTags() -> [(device: EmagicDevice, boxes: [BoxState]?, error: String?)] {
    devices.filter { !$0.offline }.map { d in
        do { return (d, try read(d, tagsOnly: true, quiet: true), nil) } catch { return (d, nil, "\(error)") }
    }
}

/// The tag, "untagged", or "tag not read" when the section holding it didn't come back.
func tagText(_ b: BoxState) -> String {
    b.tag ?? (b.sections[b.model.tagLocation.section] == nil ? "tag not read" : "untagged")
}

let usage = """
    usage: unitor list
           unitor read <n|name>
           unitor backup <n|name> <file.syx> [--allow-incomplete]
           unitor tags
           unitor tag <n|name> [--box N]                                     (dry run)
           unitor tag <n|name> [--box N] --tag MFxxxxxx --confirm CODE --write
    """

switch args.first {
case "list", nil:
    if devices.isEmpty { print("No emagic interfaces found (driver owner \(EmagicDriver.owner)).") }
    for (i, d) in devices.enumerated() {
        print("\(i + 1). \(d.name)\(d.offline ? " (offline)" : "") — \(d.portNames.count) ports: \(d.portNames.joined(separator: ", "))")
    }

case "read":
    guard args.count >= 2 else { fail("usage: unitor read <n|name>") }
    let d = pick(args[1])
    do { describe(try read(d), d) } catch { fail("\(d.name): \(error)") }

case "backup":
    args.removeFirst()
    let allowIncomplete = flag("--allow-incomplete")
    guard args.count == 2 else { fail("usage: unitor backup <n|name> <file.syx> [--allow-incomplete]") }
    let d = pick(args[0])
    let url = URL(fileURLWithPath: args[1])
    do {
        let boxes = try read(d)
        if let b = boxes.first(where: { !$0.isComplete }) {
            if !allowIncomplete { fail("Box \(b.box + 1) didn't return \(b.missing ?? "everything"); not saved. Try again, or add --allow-incomplete.") }
            note("Box \(b.box + 1) is missing \(b.missing ?? "something"); the backup is incomplete.")
        }
        try BackupFile.encode(boxes).write(to: url)
        print("Saved \(boxes.count) box(es) to \(url.path)")
    } catch { fail("\(d.name): \(error)") }

case "tags":
    var seen: [String: [String]] = [:]
    for entry in allTags() {
        let d = entry.device
        guard let boxes = entry.boxes else { print("\(d.name): no answer (\(entry.error ?? "?"))"); continue }
        for b in boxes {
            let label = boxes.count > 1 ? "\(d.name), box \(b.box + 1)" : d.name
            print("\(label): \(b.model.rawValue) \(b.version.firmware) — \(tagText(b))")
            if let t = b.tag { seen[t, default: []].append(label) }
        }
    }
    for (t, where_) in seen where where_.count > 1 { print("Warning: tag \(t) is on more than one box: \(where_.joined(separator: "; "))") }

case "tag":
    args.removeFirst()
    let write = flag("--write")
    let boxArg = option("--box")
    let tagArg = option("--tag")?.uppercased()
    let confirmArg = option("--confirm")?.uppercased()
    guard args.count == 1 else { fail(usage) }
    let d = pick(args[0])
    var boxIndex = 0
    if let boxArg {
        guard let n = Int(boxArg), (1...8).contains(n) else { fail("--box must be a number from 1 to 8, not \(boxArg).") }
        boxIndex = n - 1
    }
    if write, tagArg == nil || confirmArg == nil {
        fail("--write needs --tag and --confirm from the dry run, so the write goes to the box you reviewed, with the tag you reviewed.")
    }

    // Tags in use: on every other connected box, in the ledger of past tag writes, and in backup folder names.
    note("Reading the tags on every connected interface…")
    let others = allTags().filter { $0.device.id != d.id }
    var taken = TagLedger.knownTags()
    taken.formUnion(others.flatMap { $0.boxes ?? [] }.compactMap(\.tag))
    let unread = others.filter { $0.boxes == nil }.map(\.device.name)
        + others.flatMap { o in (o.boxes ?? []).filter { $0.sections[$0.model.tagLocation.section] == nil }.map { "\(o.device.name) box \($0.box + 1)" } }

    note("Reading \(d.name) in full…")
    let t: CoreMIDITransport
    let before: [BoxState]
    do { t = try hub.open(d); before = try Reader.readDevice(t, wake: { hub.wakeDriver(except: d) }) { note($0) } }
    catch { fail("\(d.name): \(error)") }
    guard let box = before.first(where: { $0.box == boxIndex }) else {
        fail("\(d.name) has no box \(boxIndex + 1) (found box \(before.map { String($0.box + 1) }.joined(separator: ", "))).")
    }
    taken.formUnion(before.compactMap(\.tag))
    let tag = tagArg ?? Tagging.random(avoiding: taken)
    if taken.contains(tag) { fail("Tag \(tag) is already in use (on a connected box, in the tag ledger or as a backup folder). Leave out --tag for a new one.") }
    if let b = before.first(where: { !$0.isComplete }) {
        fail("Box \(b.box + 1) on \(d.name) didn't return \(b.missing ?? "everything"), so there's no complete backup. Nothing written; try again.")
    }

    let plan: Tagging.Plan
    do { plan = try Tagging.plan(box, tag: tag) } catch { fail("Can't tag \(d.name) box \(boxIndex + 1): \(error)") }
    let code = Tagging.confirmationCode(deviceID: d.id, usbLocation: d.usbLocation, boxes: before, box: boxIndex, tag: tag)
    let folder = BackupStore.folder(tag: before.first?.tag, deviceName: d.name, deviceID: d.id)
    let idText = String(UInt32(bitPattern: d.id), radix: 16)
    let usbText = d.usbLocation.map { String(format: "%08X", UInt32(bitPattern: $0)) } ?? "?"

    print("Interface:  \(d.name) (Core MIDI ID \(idText), USB location \(usbText))")
    print("Ports:      \(d.portNames.joined(separator: ", "))")
    for b in before {
        print("\(b.box == boxIndex ? "→ " : "  ")Box \(b.box + 1):   \(b.model.rawValue) \(b.version.firmware), \(tagText(b)), read in full")
    }
    print("""
        New tag:    \(plan.tag) for box \(plan.box + 1)
        Writes:     section \(String(format: "%02X", plan.section)), bytes \(String(format: "%02X–%02X", plan.offset, plan.offset + 7)) (all zero now), nothing else
        Message:    \(hex(plan.message))
        Backup:     every box above, to \(folder.path)/
        Confirm:    \(code)
        """)
    if !unread.isEmpty { print("Note: couldn't read the tag of \(unread.joined(separator: ", ")); the new tag wasn't checked against those.") }

    guard write else {
        let name = d.name.contains(" ") ? "\"\(d.name)\"" : d.name
        print("""

            Dry run: nothing was sent. To write this tag, after the owner's go:
              unitor tag \(name)\(boxIndex > 0 ? " --box \(boxIndex + 1)" : "") --tag \(plan.tag) --confirm \(code) --write
            """)
        exit(0)
    }

    guard confirmArg == code else {
        fail("\(d.name) isn't as it was in the dry run (confirm code \(code), not \(confirmArg ?? "")): a different box on that port, or its settings changed. Nothing written; run the dry run again.")
    }
    let backup: URL
    do { backup = try BackupStore.save(before, in: folder, deviceName: d.name) } catch { fail("Couldn't save the backup, so nothing was written: \(error)") }
    print("Backed up to \(backup.path)")
    func ledger(_ event: TagLedger.Entry.Event, _ problems: [String]? = nil) throws {
        try TagLedger.append(.init(event: event, tag: plan.tag, model: plan.model.rawValue, firmware: plan.firmware,
                                   interface: d.name, uniqueID: d.id, usbLocation: d.usbLocation, ports: d.portNames,
                                   box: plan.box, backup: backup.path, problems: problems))
    }
    do { try ledger(.attempt) } catch { fail("Couldn't record the write in \(TagLedger.defaultURL.path), so nothing was written: \(error)") }
    do { try Tagging.write(plan, via: t) } catch {
        try? ledger(.failed, ["\(error)"])
        fail("Write failed: \(error). The backup is at \(backup.path).")
    }
    print("Wrote the tag. Reading every box back…")
    let after: [BoxState]
    do { after = try Reader.readDevice(t, wake: { hub.wakeDriver(except: d) }) { note($0) } } catch {
        try? ledger(.failed, ["couldn't read back: \(error)"])
        fail("Couldn't read \(d.name) back: \(error). The backup is at \(backup.path).")
    }
    let problems = Tagging.verify(plan, before: before, after: after)
    guard problems.isEmpty else {
        try? ledger(.failed, problems)
        fail("Read back with problems:\n  " + problems.joined(separator: "\n  ") + "\nStop here (docs/TAGGING.md, If something goes wrong). The backup is at \(backup.path).")
    }
    try? ledger(.verified)
    let baseline = try? BackupStore.save(after, in: BackupStore.folder(tag: after.first?.tag, deviceName: d.name, deviceID: d.id), deviceName: d.name)
    print("Verified: \(d.name) box \(boxIndex + 1) now has tag \(plan.tag), and nothing else on any box changed.")
    print("Recorded in \(TagLedger.defaultURL.path)\(baseline.map { "; a fresh backup with the tag is at \($0.path)" } ?? "").")

default:
    fail(usage)
}
