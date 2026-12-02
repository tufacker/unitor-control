// Reading everything a box will tell us: version, the 32 routing patches and its setup sections.

import Foundation

/// Everything read from one box (one emagic unit on a USB connection or behind it on an RS-422 chain).
public struct BoxState: Equatable, Sendable, Identifiable {
    public var id: Int { version.box }
    public var version: VersionInfo
    /// patch number 0–31 → 8 routing bytes
    public var patches: [Int: [UInt8]]
    public var sections: [UInt8: SetupData]
    /// Every reply as received, in order: what a backup file stores.
    public var raw: [[UInt8]]

    public init(version: VersionInfo, patches: [Int: [UInt8]] = [:], sections: [UInt8: SetupData] = [:], raw: [[UInt8]] = []) {
        self.version = version; self.patches = patches; self.sections = sections; self.raw = raw
    }

    public var box: Int { version.box }

    /// Whether every patch and every setup section the model has was read. A backup needs all of it.
    public var isComplete: Bool {
        patches.count == Emagic.patchCount && model.sections.allSatisfy { sections[$0] != nil }
    }

    /// What's missing, for messages.
    public var missing: String? {
        guard !isComplete else { return nil }
        let p = Emagic.patchCount - patches.count
        let s = model.sections.filter { sections[$0] == nil }.map { String(format: "%02X", $0) }
        return [p > 0 ? "\(p) preset\(p == 1 ? "" : "s")" : nil, s.isEmpty ? nil : "section \(s.joined(separator: ", "))"]
            .compactMap { $0 }.joined(separator: " and ")
    }
    public var model: Model { version.model }
    public var tag: String? { BoxTag.read(sections[model.tagLocation.section], model: model) }

    /// Filter byte for jack 1–8, direction in/out, in Computer Mode (section 01) or Patch Mode (section 02).
    public func filter(section: UInt8, jack: Int, output: Bool) -> UInt8? {
        sections[section]?[absolute: (jack - 1) + (output ? 8 : 0)]
    }

    /// The preset the box is on in Patch Mode (1–32), if known.
    public var activePreset: Int? {
        guard model != .mt4, let b = sections[0x02]?[absolute: 0x10] else { return nil }
        return Int(b >> 3) + 1
    }

    public var programChangeSelect: ProgramChangeSelect? {
        let byte = model == .mt4 ? sections[0x04]?[absolute: 0x41] : sections[0x02]?[absolute: 0x11]
        return byte.map(ProgramChangeSelect.init(raw:))
    }

    public var ledLevels: (io: Int?, usb: Int?)? {
        guard let g = sections[0x00], let a = g[absolute: 0x07], let b = g[absolute: 0x08] else { return nil }
        return (LEDLevel.decode(a), LEDLevel.decode(b))
    }
}

public enum Reader {
    /// How long to wait for replies. A box just powered on can ignore EEPROM queries for a moment (seen on the
    /// MT4), so box 0's version request is retried a few times before it counts as not answering.
    public struct Timing: Sendable {
        public var versionFirstBox: TimeInterval = 0.6
        public var versionChainBox: TimeInterval = 0.25
        public var data: TimeInterval = 0.5
        public var bootRetries = 4
        public init() {}
        public static let fast: Timing = { var t = Timing(); t.versionFirstBox = 0.05; t.versionChainBox = 0.02; t.data = 0.05; t.bootRetries = 1; return t }()
    }

    /// Read every box on this USB connection (box 0, and boxes 1–7 behind it on an RS-422 chain).
    ///
    /// `wake` is called once if box 0 doesn't answer, before asking it again. With real hardware it's
    /// `CoreMIDIHub.wakeDriver(except:)`: after an MT4 is plugged in, its replies can stay stuck until another
    /// emagic interface has been talked to (PROTOCOL.md §6).
    /// With `tagsOnly`, each box gets its version and the section holding its tag, nothing else (fast; for listing
    /// tags, not for backups).
    public static func readDevice(_ t: SysExTransport, timing: Timing = Timing(), wake: (() -> Void)? = nil,
                                  tagsOnly: Bool = false, progress: ((String) -> Void)? = nil) throws -> [BoxState] {
        var boxes: [BoxState] = []
        for box in 0..<8 {
            let tries = box == 0 ? timing.bootRetries : 1
            var reply: [UInt8]?
            func ask() throws {
                for _ in 0..<tries where reply == nil {
                    reply = try t.request(Codec.versionRequest(box: box),
                                          timeout: box == 0 ? timing.versionFirstBox : timing.versionChainBox,
                                          match: Match.reply(Emagic.versionReply, box: box))
                }
            }
            try ask()
            if reply == nil, box == 0, let wake {
                wake()
                try ask()
            }
            guard let reply else {
                if box == 0 { throw UnitorError.noReply("the interface didn't answer a version request") }
                continue
            }
            progress?("Reading box \(box + 1)…")
            boxes.append(try readBox(t, version: VersionInfo.parse(reply), versionReply: reply, timing: timing,
                                     tagsOnly: tagsOnly, progress: progress))
            if box == 0, !boxes[0].model.chainable { break }
        }
        return boxes
    }

    public static func readBox(_ t: SysExTransport, version: VersionInfo, versionReply: [UInt8],
                               timing: Timing = Timing(), tagsOnly: Bool = false,
                               progress: ((String) -> Void)? = nil) throws -> BoxState {
        var state = BoxState(version: version, raw: [versionReply])
        for n in 0..<Emagic.patchCount where !tagsOnly {
            if let r = try t.request(Codec.patchRequest(box: version.box, patch: n), timeout: timing.data,
                                     match: Match.reply(Emagic.patchReply, box: version.box, first: UInt8(n))) {
                state.raw.append(r)
                state.patches[n] = try PatchData.parse(r).routing
            }
            if n % 8 == 7 { progress?("Box \(version.box + 1): patches \(n + 1) of 32") }
        }
        for s in version.model.sections where !tagsOnly || s == version.model.tagLocation.section {
            if let r = try t.request(Codec.setupRequest(box: version.box, section: s), timeout: timing.data,
                                     match: Match.reply(Emagic.setupReply, box: version.box, first: s)) {
                state.raw.append(r)
                state.sections[s] = try SetupData.parse(r)
            }
        }
        return state
    }

    public static func readPatch(_ t: SysExTransport, box: Int, patch: Int, timeout: TimeInterval = 0.8) throws -> [UInt8] {
        guard let r = try t.request(Codec.patchRequest(box: box, patch: patch), timeout: timeout,
                                    match: Match.reply(Emagic.patchReply, box: box, first: UInt8(patch))) else {
            throw UnitorError.noReply("box \(box + 1) patch \(patch + 1)")
        }
        return try PatchData.parse(r).routing
    }

    public static func readSection(_ t: SysExTransport, box: Int, section: UInt8, timeout: TimeInterval = 0.8) throws -> SetupData {
        guard let r = try t.request(Codec.setupRequest(box: box, section: section), timeout: timeout,
                                    match: Match.reply(Emagic.setupReply, box: box, first: section)) else {
            throw UnitorError.noReply(String(format: "box %d section %02X", box + 1, section))
        }
        return try SetupData.parse(r)
    }
}
