// Giving a box its first ID tag (docs/TAGGING.md, PROTOCOL.md §7b).
//
// The guard refuses every write to the tag bytes. The one exception is a first tag on an untagged box, planned
// here: the box must be read in full, of a model and firmware the tag write was verified on, and hold zeros where
// the tag goes. The plan carries a `Guard.Permit` for exactly that one message; nothing else can make one.
// A tag that is already there is never overwritten.

import Foundation

extension Guard {
    /// Permission to send one exact first-tag write. Only `Tagging.plan` creates one.
    public struct Permit: Sendable, Equatable {
        public let message: [UInt8]
        init(message: [UInt8]) { self.message = message }
    }

    /// Like `check(_:)`, but lets through the one tag write `permit` was made for. Anything else is checked as usual.
    public static func check(_ m: [UInt8], permit: Permit?) throws {
        guard let permit, permit.message == m else { return try check(m) }
        guard Tagging.isTagWrite(m) else { throw UnitorError.refused("the permit is only for a box ID tag write") }
    }
}

public enum Tagging {
    /// Models and firmware the tag write was verified on, with the box read back healthy afterwards and after a
    /// power cycle (PROTOCOL.md §7b). Others are refused until someone verifies them.
    public static let verified: [Model: Set<String>] = [.amt8: ["2.04"], .unitor8: ["2.04"], .mt4: ["1.07"]]

    /// "MF" + 6 upper-case hex digits.
    public static func isValid(_ tag: String) -> Bool {
        let b = Array(tag.utf8)
        return b.count == Emagic.tagLength && b.prefix(2) == [0x4D, 0x46]
            && b.dropFirst(2).allSatisfy { "0123456789ABCDEF".utf8.contains($0) }
    }

    /// A new random tag that isn't in `taken`.
    public static func random(avoiding taken: Set<String> = []) -> String {
        while true {
            let t = "MF" + String(format: "%06X", UInt32.random(in: 0...0xFFFFFF))
            if !taken.contains(t) { return t }
        }
    }

    public struct Plan: Sendable {
        public let box: Int
        public let model: Model
        public let firmware: String
        public let tag: String
        public let section: UInt8
        public let offset: Int
        public let message: [UInt8]
        public let permit: Guard.Permit
    }

    /// Check everything that can be checked before writing, and build the one message. Throws `refused` with the
    /// reason when the box can't be tagged.
    public static func plan(_ box: BoxState, tag: String) throws -> Plan {
        guard isValid(tag) else { throw UnitorError.refused("\(tag) isn't a tag: it must be MF and 6 upper-case hex digits") }
        guard box.isComplete else {
            throw UnitorError.refused("box \(box.box + 1) wasn't read in full (\(box.missing ?? "?") missing), so it can't be backed up first")
        }
        guard verified[box.model]?.contains(box.version.firmware) == true else {
            throw UnitorError.refused("tag writes haven't been verified on a \(box.model.rawValue) with firmware \(box.version.firmware)")
        }
        if let existing = box.tag { throw UnitorError.refused("box \(box.box + 1) already has tag \(existing); a tag is never overwritten") }
        let (section, offset) = box.model.tagLocation
        guard let data = box.sections[section] else { throw UnitorError.refused("section \(section) wasn't read") }
        let current = (offset..<(offset + Emagic.tagLength)).map { data[absolute: $0] }
        guard current.allSatisfy({ $0 == 0 }) else {
            let shown = current.map { $0.map { String(format: "%02X", $0) } ?? "??" }.joined(separator: " ")
            throw UnitorError.refused("the tag bytes aren't empty (\(shown)); they're left alone")
        }
        let m = try Codec.frame(Emagic.setupWrite, box: box.box,
                                payload: [section, UInt8(offset), UInt8(Emagic.tagLength - 1)] + Codec.nibblize(Array(tag.utf8)))
        guard isTagWrite(m) else { throw UnitorError.protocolError("built a message that isn't a tag write") }
        return Plan(box: box.box, model: box.model, firmware: box.version.firmware, tag: tag,
                    section: section, offset: offset, message: m, permit: Guard.Permit(message: m))
    }

    /// Check the tag bytes are still empty on this connection, send the planned write, and give the EEPROM a moment.
    public static func write(_ plan: Plan, via t: SysExTransport, settle: TimeInterval = 0.5) throws {
        let now = try Reader.readSection(t, box: plan.box, section: plan.section)
        let bytes = (plan.offset..<(plan.offset + Emagic.tagLength)).map { now[absolute: $0] }
        guard bytes.allSatisfy({ $0 == 0 }) else {
            throw UnitorError.refused("box \(plan.box + 1)'s tag bytes aren't empty any more; nothing was written")
        }
        try t.send(plan.message, permit: plan.permit)
        Thread.sleep(forTimeInterval: settle)
    }

    /// Compare full reads of the whole connection from before and after the write. Returns problems; empty means
    /// the tag is on the planned box and nothing else on any box changed.
    public static func verify(_ plan: Plan, before: [BoxState], after: [BoxState]) -> [String] {
        var problems: [String] = []
        for old in before {
            let name = "box \(old.box + 1)"
            guard let new = after.first(where: { $0.box == old.box }) else { problems.append("\(name) didn't answer afterwards"); continue }
            if !new.isComplete { problems.append("\(name) wasn't read back in full (\(new.missing ?? "?") missing)") }
            if new.model != old.model || new.version.firmware != old.version.firmware {
                problems.append("\(name) is now a \(new.model.rawValue) \(new.version.firmware), not the \(old.model.rawValue) \(old.version.firmware) it was")
            }
            if old.box == plan.box {
                if new.tag != plan.tag { problems.append("\(name): read back tag \(new.tag ?? "none") instead of \(plan.tag)") }
            } else if new.tag != old.tag {
                problems.append("\(name)'s tag changed from \(old.tag ?? "none") to \(new.tag ?? "none")")
            }
            for n in old.patches.keys.sorted() where new.patches[n] != nil && new.patches[n] != old.patches[n] {
                problems.append("\(name) preset \(n + 1) changed")
            }
            let tagBytes = plan.offset..<(plan.offset + Emagic.tagLength)
            for (s, sec) in old.sections.sorted(by: { $0.key < $1.key }) {
                guard let newSec = new.sections[s] else { continue }
                for i in sec.data.indices {
                    let abs = sec.offset + i
                    if old.box == plan.box, s == plan.section, tagBytes.contains(abs) { continue }
                    if newSec[absolute: abs] != sec.data[i] {
                        problems.append(String(format: "%@ section %02X byte %02X changed", name, s, abs))
                    }
                }
            }
        }
        for extra in after where !before.contains(where: { $0.box == extra.box }) {
            problems.append("box \(extra.box + 1) appeared that wasn't there before")
        }
        return problems
    }

    /// A short code for "this exact box, as read": the interface's Core MIDI unique ID and USB location, the box,
    /// the tag, and every byte read from every box on the connection. The dry run prints it; `--write` refuses if a
    /// fresh read gives a different one, so the write goes to the box that was reviewed, unchanged since.
    public static func confirmationCode(deviceID: Int32, usbLocation: Int32?, boxes: [BoxState], box: Int, tag: String) -> String {
        var h = FNV1a()
        h.add("\(deviceID) \(usbLocation ?? -1) \(box) \(tag)".utf8)
        for b in boxes.sorted(by: { $0.box < $1.box }) {
            h.add([UInt8(b.box)])
            for r in b.raw { h.add(r) }
        }
        return String(format: "%08X", UInt32(truncatingIfNeeded: h.value ^ (h.value >> 32)))
    }

    /// Whether `m` is exactly a setup write of a well-formed tag to one box's tag bytes.
    static func isTagWrite(_ m: [UInt8]) -> Bool {
        guard Codec.isEmagic(m), m.count == 8 + 3 + 2 * Emagic.tagLength + 1, m[5] == Emagic.setupWrite, m[6] == 0,
              m[7] != Emagic.allBoxes, m[7] & 0x47 == 0 else { return false }
        let section = m[8], offset = Int(m[9]), count = Int(m[10]) + 1
        guard count == Emagic.tagLength,
              Model.allCases.contains(where: { $0.tagLocation.section == section && $0.tagLocation.offset == offset }),
              let data = try? Codec.denibblize(Array(m[11..<(m.count - 1)])),
              let tag = String(bytes: data, encoding: .ascii) else { return false }
        return isValid(tag)
    }
}

/// 64-bit FNV-1a: a stable fingerprint (not a security measure).
struct FNV1a {
    private(set) var value: UInt64 = 0xcbf29ce484222325
    mutating func add<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        for b in bytes { value = (value ^ UInt64(b)) &* 0x100000001b3 }
    }
}

/// A permanent record of every tag write: one line when it starts and one when it ends, in
/// `Backups/tags.jsonl`. Lines are only ever added. It answers "which tags exist?" even for boxes that aren't
/// connected, and "which backup was taken just before this box was tagged?" for restores.
public enum TagLedger {
    public struct Entry: Codable, Sendable, Equatable {
        public enum Event: String, Codable, Sendable { case attempt, verified, failed }
        public var date: Date
        public var event: Event
        public var tag: String
        public var model: String
        public var firmware: String
        public var interface: String
        public var uniqueID: Int32
        public var usbLocation: Int32?
        public var ports: [String]
        public var box: Int
        public var backup: String
        public var problems: [String]?

        public init(date: Date = Date(), event: Event, tag: String, model: String, firmware: String, interface: String,
                    uniqueID: Int32, usbLocation: Int32?, ports: [String], box: Int, backup: String, problems: [String]? = nil) {
            self.date = date; self.event = event; self.tag = tag; self.model = model; self.firmware = firmware
            self.interface = interface; self.uniqueID = uniqueID; self.usbLocation = usbLocation; self.ports = ports
            self.box = box; self.backup = backup; self.problems = problems
        }
    }

    public static var defaultURL: URL { BackupStore.root.appendingPathComponent("tags.jsonl") }

    public static func append(_ e: Entry, to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        var line = try enc.encode(e)
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: line)
    }

    public static func entries(at url: URL = defaultURL) -> [Entry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? dec.decode(Entry.self, from: Data($0.utf8)) }
    }

    /// Every tag the ledger has seen attempted (a failed attempt may still have reached the box), plus backup
    /// folders named after a tag.
    public static func knownTags(at url: URL = defaultURL, backups: URL = BackupStore.root) -> Set<String> {
        var tags = Set(entries(at: url).map(\.tag))
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []
        tags.formUnion(folders.filter(Tagging.isValid))
        return tags
    }

    /// For a backup file: box → the tag written to that box right after the backup was taken.
    public static func tagsWritten(after backup: URL, at url: URL = defaultURL) -> [Int: String] {
        let path = backup.standardizedFileURL.path
        var out: [Int: String] = [:]
        for e in entries(at: url) where e.event == .attempt && URL(fileURLWithPath: e.backup).standardizedFileURL.path == path {
            out[e.box] = e.tag
        }
        return out
    }
}

