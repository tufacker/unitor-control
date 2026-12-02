// Turning edits into writes, and writing them safely.
//
// Every patch (11) and setup (13) write goes straight into the box's EEPROM and is permanent. So:
//   1. Edits are collected in a Draft; nothing is sent while editing.
//   2. Planner.plan compares the draft with what was read and lists each write with its before and after.
//   3. Planner.apply re-reads each target first and stops if the box changed since it was read (another app,
//      the front panel), sends the write, then reads it back and stops at the first mismatch.
// Taking a backup before the first write is the caller's job (the app does it every time).
// Writes are only ever built by Codec, so the forbidden commands and protected bytes can't be produced.

import Foundation

/// Unsent edits, keyed by box.
public struct Draft: Equatable, Sendable {
    /// (box, patch 0–31) → new routing (8 bytes)
    public var routes: [BoxPatch: [UInt8]] = [:]
    /// (box, section, absolute offset) → new byte
    public var bytes: [BoxByte: UInt8] = [:]

    public init() {}
    public var isEmpty: Bool { routes.isEmpty && bytes.isEmpty }
    public var count: Int { routes.count + bytes.count }

    public struct BoxPatch: Hashable, Sendable { public let box: Int; public let patch: Int
        public init(box: Int, patch: Int) { self.box = box; self.patch = patch } }
    public struct BoxByte: Hashable, Sendable { public let box: Int; public let section: UInt8; public let offset: Int
        public init(box: Int, section: UInt8, offset: Int) { self.box = box; self.section = section; self.offset = offset } }

    /// Set a route edit; drops it again if it matches what the box already has.
    public mutating func setRouting(_ routing: [UInt8], box: Int, patch: Int, current: [UInt8]?) {
        let key = BoxPatch(box: box, patch: patch)
        if routing == current { routes[key] = nil } else { routes[key] = routing }
    }

    /// Set a byte edit; drops it again if it matches what the box already has.
    public mutating func setByte(_ value: UInt8, box: Int, section: UInt8, offset: Int, current: UInt8?) {
        let key = BoxByte(box: box, section: section, offset: offset)
        if value == current { bytes[key] = nil } else { bytes[key] = value }
    }

    public mutating func discard(box: Int) {
        routes = routes.filter { $0.key.box != box }
        bytes = bytes.filter { $0.key.box != box }
    }
}

/// One planned write, with what it changes and how to check it.
public struct WriteItem: Identifiable, Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case patch(box: Int, patch: Int, before: [UInt8], after: [UInt8])
        case setup(box: Int, section: UInt8, offset: Int, before: [UInt8], after: [UInt8])
    }
    public let id = UUID()
    public let target: Target
    public let message: [UInt8]
    public let summary: String

    public var box: Int {
        switch target { case .patch(let b, _, _, _), .setup(let b, _, _, _, _): return b }
    }

    public static func == (a: WriteItem, b: WriteItem) -> Bool { a.target == b.target && a.message == b.message }
}

public struct WriteResult: Sendable, Equatable {
    public let item: WriteItem
    public let verified: Bool
    public let note: String?
}

public enum Planner {
    /// The writes that turn `boxes` (as read) into `draft`. Throws if an edit would touch a protected byte.
    public static func plan(_ draft: Draft, against boxes: [BoxState]) throws -> [WriteItem] {
        var items: [WriteItem] = []
        let byBox = Dictionary(uniqueKeysWithValues: boxes.map { ($0.box, $0) })
        for (key, after) in draft.routes.sorted(by: { ($0.key.box, $0.key.patch) < ($1.key.box, $1.key.patch) }) {
            guard let box = byBox[key.box], let before = box.patches[key.patch] else {
                throw UnitorError.protocolError("box \(key.box + 1) patch \(key.patch + 1) hasn't been read")
            }
            guard before != after else { continue }
            if let mask = Routing.visibleMask(for: box.model),
               zip(zip(before, after), mask).contains(where: { pair, m in (pair.0 ^ pair.1) & ~m != 0 }) {
                throw UnitorError.refused("box \(key.box + 1) preset \(key.patch + 1): the \(box.model.rawValue) has no such input or output")
            }
            items.append(WriteItem(target: .patch(box: key.box, patch: key.patch, before: before, after: after),
                                   message: try Codec.patchWrite(box: key.box, patch: key.patch, routing: after),
                                   summary: routeSummary(before: before, after: after, model: box.model, patch: key.patch)))
        }
        // Byte edits: adjacent offsets in one section become one write.
        var bySection: [Pair: [(Int, UInt8)]] = [:]
        for (k, v) in draft.bytes { bySection[Pair(box: k.box, section: k.section), default: []].append((k.offset, v)) }
        for (key, edits) in bySection.sorted(by: { ($0.key.box, $0.key.section) < ($1.key.box, $1.key.section) }) {
            guard let box = byBox[key.box], let sec = box.sections[key.section] else {
                throw UnitorError.protocolError(String(format: "box %d section %02X hasn't been read", key.box + 1, key.section))
            }
            if let outside = edits.first(where: { sec[absolute: $0.0] == nil }) {
                throw UnitorError.protocolError(String(format: "section %02X offset %02X wasn't in what the box returned", key.section, outside.0))
            }
            let changed = edits.filter { sec[absolute: $0.0] != $0.1 }.sorted { $0.0 < $1.0 }
            for run in runs(changed.map(\.0)) {
                let after = run.map { o in changed.first { $0.0 == o }!.1 }
                let before = run.compactMap { sec[absolute: $0] }
                guard !isProtected(model: box.model, section: key.section, offsets: run) else {
                    throw UnitorError.refused(String(format: "section %02X offset %02X is protected", key.section, run[0]))
                }
                items.append(WriteItem(target: .setup(box: key.box, section: key.section, offset: run[0], before: before, after: after),
                                       message: try Codec.setupWrite(box: key.box, section: key.section, offset: run[0], data: after),
                                       summary: setupSummary(section: key.section, offset: run[0], before: before, after: after)))
            }
        }
        return items
    }

    /// The fewest writes that bring `boxes` back to `backup`. Only what Unitor Control can edit is restored:
    /// routing presets, the per-port filters (sections 01/02, offsets 00–0F) and the LED bytes (Global 07/08).
    /// Timecode, click input, Patch Change, the active preset, the MT4's global bytes and the box ID tag are left
    /// as they are. A backup made from a box with a different ID tag is refused, with one exception: a backup taken
    /// just before a box got its first tag (`taggedSince`, box → that tag, from `TagLedger.tagsWritten(after:)`)
    /// restores to the box carrying exactly that tag.
    public static func planRestore(_ backup: [BoxState], against boxes: [BoxState],
                                   taggedSince: [Int: String] = [:]) throws -> [WriteItem] {
        var draft = Draft()
        for b in backup {
            guard let cur = boxes.first(where: { $0.box == b.box }) else {
                throw UnitorError.refused("the backup has box \(b.box + 1), which isn't connected")
            }
            guard cur.model == b.model else {
                throw UnitorError.refused("box \(b.box + 1) is a \(cur.model.rawValue); the backup is of a \(b.model.rawValue)")
            }
            let sameBox = cur.tag == b.tag || (b.tag == nil && cur.tag != nil && cur.tag == taggedSince[b.box])
            guard sameBox else {
                throw UnitorError.refused("box \(b.box + 1) has ID tag \(cur.tag ?? "none"); the backup was made from a box tagged \(b.tag ?? "none")")
            }
            for (n, r) in b.patches where cur.patches[n] != nil && cur.patches[n] != r {
                draft.routes[.init(box: b.box, patch: n)] = r
            }
            for (s, data) in b.sections {
                guard let curSec = cur.sections[s] else { continue }
                for (i, v) in data.data.enumerated() {
                    let off = data.offset + i
                    if isRestorable(section: s, offset: off), let now = curSec[absolute: off], now != v {
                        draft.bytes[.init(box: b.box, section: s, offset: off)] = v
                    }
                }
            }
        }
        return try plan(draft, against: boxes)
    }

    /// Setup bytes a restore may write: what the app itself can edit.
    public static func isRestorable(section: UInt8, offset: Int) -> Bool {
        switch section {
        case 0x00: return Emagic.globalWritable.contains(offset)
        case 0x01, 0x02: return (0x00..<0x10).contains(offset)
        default: return false
        }
    }

    /// Write each item: check the box still holds `before`, send, wait, read back. Stops at the first problem.
    public static func apply(_ items: [WriteItem], via t: SysExTransport, settle: TimeInterval = 0.3,
                             progress: ((Int, WriteItem) -> Void)? = nil) throws -> [WriteResult] {
        var results: [WriteResult] = []
        for (i, item) in items.enumerated() {
            progress?(i, item)
            let now = try read(item.target, via: t)
            guard now == before(item.target) else {
                results.append(WriteResult(item: item, verified: false,
                                           note: "The box changed since it was read (now \(hex(now))); nothing written. Refresh and try again."))
                return results
            }
            try t.fire(item.message, settle: settle)
            let back = try read(item.target, via: t)
            let ok = back == after(item.target)
            results.append(WriteResult(item: item, verified: ok, note: ok ? nil : "Read back \(hex(back)) instead of \(hex(after(item.target)))."))
            if !ok { return results }
        }
        return results
    }

    // MARK: - Helpers

    struct Pair: Hashable { let box: Int; let section: UInt8 }

    public static func isProtected(model: Model, section: UInt8, offsets: [Int]) -> Bool {
        offsets.contains { Guard.isProtected(section: section, offset: $0) }
    }

    static func read(_ target: WriteItem.Target, via t: SysExTransport) throws -> [UInt8] {
        switch target {
        case .patch(let box, let patch, _, _):
            return try Reader.readPatch(t, box: box, patch: patch)
        case .setup(let box, let section, let offset, let before, _):
            let s = try Reader.readSection(t, box: box, section: section)
            return (offset..<(offset + before.count)).map { s[absolute: $0] ?? 0 }
        }
    }

    static func before(_ t: WriteItem.Target) -> [UInt8] {
        switch t { case .patch(_, _, let b, _), .setup(_, _, _, let b, _): return b }
    }

    static func after(_ t: WriteItem.Target) -> [UInt8] {
        switch t { case .patch(_, _, _, let a), .setup(_, _, _, _, let a): return a }
    }

    static func runs(_ offsets: [Int]) -> [[Int]] {
        var out: [[Int]] = []
        for o in offsets.sorted() {
            if let last = out.last?.last, o == last + 1 { out[out.count - 1].append(o) } else { out.append([o]) }
        }
        return out
    }

    static func routeSummary(before: [UInt8], after: [UInt8], model: Model, patch: Int) -> String {
        var parts: [String] = []
        for o in 1...8 where before[o - 1] != after[o - 1] {
            let ins = Routing.inputs(of: after, output: o)
            parts.append("Out \(o) ← " + (ins.isEmpty ? "nothing" : ins.map { "In \($0)" }.joined(separator: ", ")))
        }
        return "Preset \(patch + 1): " + parts.joined(separator: "; ")
    }

    static func setupSummary(section: UInt8, offset: Int, before: [UInt8], after: [UInt8]) -> String {
        let name = Section.all[section]?.name ?? String(format: "section %02X", section)
        if (section == 0x01 || section == 0x02), offset < 0x10 {
            return zip(before.indices, after).map { i, v in
                let o = offset + i
                let port = o < 8 ? "In \(o + 1)" : "Out \(o - 7)"
                let blocked = FilterClass.allCases.filter { v & $0.bit != 0 }.map(\.label)
                return "\(name), \(port) filter: " + (blocked.isEmpty ? "nothing blocked" : blocked.joined(separator: ", "))
            }.joined(separator: "; ")
        }
        return String(format: "%@ bytes %02X: %@ → %@", name, offset, hex(before), hex(after))
    }
}
