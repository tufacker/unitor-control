// emagic Unitor8 / AMT8 / MT4 SysEx: pure encode/decode, no I/O.
//
// The specification, with how each fact was established, is docs/PROTOCOL.md. Read it before changing a byte.
// Frame: F0 00 20 31 64 <cmd> 00 <addr> <payload> F7. Requests address `box << 3` only; replies carry the
// model in the low three bits. Data bytes travel nibblized (high nibble, then low). Length fields are count − 1.

import Foundation

public enum UnitorError: Error, Equatable, CustomStringConvertible {
    case protocolError(String)
    case noReply(String)
    case refused(String)

    public var description: String {
        switch self {
        case .protocolError(let s): return s
        case .noReply(let s): return "No reply: \(s)"
        case .refused(let s): return s
        }
    }
}

public enum Emagic {
    public static let header: [UInt8] = [0xF0, 0x00, 0x20, 0x31, 0x64]
    public static let allBoxes: UInt8 = 0x7F

    // Commands (PROTOCOL.md §3).
    public static let scan: UInt8 = 0x03, scanReply: UInt8 = 0x04
    public static let version: UInt8 = 0x0B, versionReply: UInt8 = 0x7B
    public static let patchSelect: UInt8 = 0x10
    public static let patchWrite: UInt8 = 0x11, patchRequest: UInt8 = 0x12, patchReply: UInt8 = 0x7A
    public static let setupWrite: UInt8 = 0x13, setupRequest: UInt8 = 0x14, setupReply: UInt8 = 0x79

    /// Never sent by this library: box renumbering and firmware / EEPROM programming (PROTOCOL.md §3, §8).
    public static let forbiddenCommands: Set<UInt8> = [0x05, 0x0C, 0x0F, 0x7D, 0x7F]

    public static let lastStoredPatch: UInt8 = 0x40
    public static let patchCount = 32

    /// Each input routed to every output except its own number.
    public static let factoryPatch: [UInt8] = [0xFE, 0xFD, 0xFB, 0xF7, 0xEF, 0xDF, 0xBF, 0x7F]
    /// Active Sensing + System Reset filtered, as shipped.
    public static let factoryFilter: UInt8 = 0x24

    /// Global section: only the two LED brightness bytes may ever be written. The rest holds the F5 port-select
    /// protocol and unnamed constants; emagic's own "initialise Global" broke cable 0 and the AMT8.
    public static let globalWritable: Set<Int> = [0x07, 0x08]
    /// MT4 Global tail: unknown, non-zero from the factory. Never written.
    public static let mt4ProtectedTail: Set<Int> = [0x7D, 0x7E, 0x7F]

    /// Box ID tag: 8 ASCII bytes "MF" + 6 hex digits in bytes that are zero from the factory and used by nothing.
    public static let tagLength = 8
}

public enum Model: String, Codable, Sendable, CaseIterable {
    case unitor8 = "Unitor8", amt8 = "AMT8", mt4 = "MT4"

    public init?(code: UInt8) {
        switch code {
        case 0: self = .unitor8
        case 1: self = .amt8
        case 2: self = .mt4
        default: return nil
        }
    }

    public var outputs: Int { self == .mt4 ? 4 : 8 }
    public var inputs: Int { self == .mt4 ? 2 : 8 }
    /// Boxes that can have further boxes behind them on an RS-422 chain.
    public var chainable: Bool { self != .mt4 }
    /// Setup sections the model answers (the MT4 only answers section 04; the AMT8 has no click input).
    public var sections: [UInt8] {
        switch self {
        case .unitor8: return [0x00, 0x01, 0x02, 0x03]
        case .amt8: return [0x00, 0x01, 0x02]
        case .mt4: return [0x04]
        }
    }
    /// Whether the box has per-port MIDI filters (sections 01/02).
    public var hasFilters: Bool { self != .mt4 }
    /// (section, absolute offset) of the box ID tag.
    public var tagLocation: (section: UInt8, offset: Int) {
        self == .mt4 ? (0x04, 0x60) : (0x01, 0x30)
    }
}

/// A setup section: where it starts and how long it is (PROTOCOL.md §5).
public struct Section: Sendable, Equatable {
    public let number: UInt8
    public let name: String
    public let offset: Int
    public let size: Int

    public static let all: [UInt8: Section] = [
        0x00: Section(number: 0x00, name: "Global", offset: 0x00, size: 0x20),
        0x01: Section(number: 0x01, name: "Computer Mode Setup", offset: 0x00, size: 0x40),
        0x02: Section(number: 0x02, name: "Patch Mode Setup", offset: 0x00, size: 0x40),
        0x03: Section(number: 0x03, name: "Click Input Setup", offset: 0x00, size: 0x41),
        0x04: Section(number: 0x04, name: "MT4 Global Setup", offset: 0x40, size: 0x40),
    ]

    public static func named(_ number: UInt8) throws -> Section {
        guard let s = all[number] else { throw UnitorError.protocolError(String(format: "unknown setup section %02X", number)) }
        return s
    }
}

/// The seven message classes an emagic port can filter (1 = blocked). One bit covers clock and transport.
public enum FilterClass: String, CaseIterable, Codable, Sendable, Identifiable {
    case mtc, sysex, activeSensing, tuneRequest, realtime, reset, songSelect

    public var id: String { rawValue }
    public var bit: UInt8 {
        switch self {
        case .mtc: return 0x01
        case .sysex: return 0x02
        case .activeSensing: return 0x04
        case .tuneRequest: return 0x08
        case .realtime: return 0x10
        case .reset: return 0x20
        case .songSelect: return 0x40
        }
    }
    public var label: String {
        switch self {
        case .mtc: return "MTC"
        case .sysex: return "SysEx"
        case .activeSensing: return "Active Sensing"
        case .tuneRequest: return "Tune Request"
        case .realtime: return "Clock & Transport"
        case .reset: return "System Reset"
        case .songSelect: return "Song Select"
        }
    }

    public static func decode(_ byte: UInt8) -> Set<FilterClass> { Set(allCases.filter { byte & $0.bit != 0 }) }
    public static func encode(_ classes: Set<FilterClass>) -> UInt8 { classes.reduce(0) { $0 | $1.bit } }
}

// MARK: - Primitives

public enum Codec {
    public static func addr(_ box: Int) throws -> UInt8 {
        if box == Int(Emagic.allBoxes) { return Emagic.allBoxes }
        guard (0...7).contains(box) else { throw UnitorError.protocolError("box must be 0–7, got \(box)") }
        return UInt8(box << 3)
    }

    public static func nibblize(_ data: [UInt8]) -> [UInt8] { data.flatMap { [$0 >> 4, $0 & 0x0F] } }

    public static func denibblize(_ nibbles: [UInt8]) throws -> [UInt8] {
        guard nibbles.count % 2 == 0 else { throw UnitorError.protocolError("odd nibble count \(nibbles.count)") }
        guard nibbles.allSatisfy({ $0 <= 0x0F }) else { throw UnitorError.protocolError("nibble > 0x0F") }
        return stride(from: 0, to: nibbles.count, by: 2).map { (nibbles[$0] << 4) | nibbles[$0 + 1] }
    }

    /// Internal: messages are only built by the named builders below, each of which ends in Guard.check.
    static func frame(_ cmd: UInt8, box: Int, payload: [UInt8] = []) throws -> [UInt8] {
        guard Guard.allowedCommands.contains(cmd) else {
            throw UnitorError.refused(String(format: "command %02X is not one this library sends", cmd))
        }
        guard payload.allSatisfy({ $0 <= 0x7F }) else { throw UnitorError.protocolError("payload byte > 0x7F") }
        return Emagic.header + [cmd, 0x00, try addr(box)] + payload + [0xF7]
    }

    public static func isEmagic(_ msg: [UInt8]) -> Bool {
        msg.count >= 9 && Array(msg.prefix(5)) == Emagic.header && msg.last == 0xF7
    }

    /// (cmd, addr byte, payload). Throws for anything that isn't an emagic message.
    public static func parse(_ msg: [UInt8]) throws -> (cmd: UInt8, addr: UInt8, payload: [UInt8]) {
        guard isEmagic(msg), msg[6] == 0x00 else { throw UnitorError.protocolError("not an emagic message: \(hex(msg))") }
        return (msg[5], msg[7], Array(msg[8..<(msg.count - 1)]))
    }

    /// addr byte 0rbbbggg → (box, model code, ROM flag).
    public static func splitAddr(_ a: UInt8) -> (box: Int, model: UInt8, rom: Bool) {
        (Int((a >> 3) & 0x07), a & 0x07, a & 0x40 != 0)
    }

    // MARK: Requests

    public static func scan() throws -> [UInt8] { try frame(Emagic.scan, box: Int(Emagic.allBoxes)) }
    public static func versionRequest(box: Int = 0) throws -> [UInt8] { try frame(Emagic.version, box: box) }

    public static func patchRequest(box: Int, patch: Int) throws -> [UInt8] {
        try checkPatch(patch)
        return try frame(Emagic.patchRequest, box: box, payload: [UInt8(patch)])
    }

    public static func setupRequest(box: Int, section: UInt8) throws -> [UInt8] {
        let s = try Section.named(section)
        return try frame(Emagic.setupRequest, box: box, payload: [section, UInt8(s.offset), UInt8(s.size - 1)])
    }

    // MARK: Writes (go through Planner, which takes a backup first and reads back after)

    public static func patchWrite(box: Int, patch: Int, routing: [UInt8]) throws -> [UInt8] {
        try checkPatch(patch)
        guard (0...7).contains(box) else { throw UnitorError.refused("writes go to one box (0–7), never to all") }
        guard routing.count == 8 else { throw UnitorError.protocolError("a patch is exactly 8 routing bytes (one per output)") }
        let m = try frame(Emagic.patchWrite, box: box, payload: [UInt8(patch), 0x00] + nibblize(routing))
        try Guard.check(m)
        return m
    }

    /// Write `data` at absolute `offset` of `section` (as the device addresses it).
    public static func setupWrite(box: Int, section: UInt8, offset: Int, data: [UInt8]) throws -> [UInt8] {
        let s = try Section.named(section)
        guard !data.isEmpty else { throw UnitorError.protocolError("empty write") }
        guard s.offset <= offset, offset + data.count <= s.offset + s.size else {
            throw UnitorError.refused(String(format: "%@: write %02X+%d outside %02X+%d", s.name, offset, data.count, s.offset, s.size))
        }
        guard (0...7).contains(box) else { throw UnitorError.refused("writes go to one box (0–7), never to all") }
        if let bad = (offset..<(offset + data.count)).first(where: { Guard.isProtected(section: section, offset: $0) }) {
            throw UnitorError.refused(Guard.reason(section: section, offset: bad))
        }
        let m = try frame(Emagic.setupWrite, box: box,
                          payload: [section, UInt8(offset), UInt8(data.count - 1)] + nibblize(data))
        try Guard.check(m)
        return m
    }

    /// Recall a stored patch on every box (transient: not written to EEPROM).
    public static func patchSelect(_ patch: Int) throws -> [UInt8] {
        if patch != Int(Emagic.lastStoredPatch) { try checkPatch(patch) }
        return try frame(Emagic.patchSelect, box: Int(Emagic.allBoxes), payload: [UInt8(patch)])
    }

    static func checkPatch(_ patch: Int) throws {
        guard (0..<Emagic.patchCount).contains(patch) else { throw UnitorError.protocolError("patch must be 0–31, got \(patch)") }
    }
}

public func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

public func bytes(fromHex s: String) -> [UInt8] {
    s.split(whereSeparator: { $0 == " " || $0 == "\n" }).compactMap { UInt8($0, radix: 16) }
}

// MARK: - The safety check every outgoing message passes

/// The rules in PROTOCOL.md §8, applied to finished messages. Codec's builders run it, and so does every
/// transport before sending, so nothing that breaks a rule can leave the Mac even if built by hand.
public enum Guard {
    /// Requests, patch and setup writes, patch select and panic. Everything else (box renumbering, firmware and
    /// EEPROM programming, and commands we don't know) is refused.
    public static let allowedCommands: Set<UInt8> = [0x03, 0x0B, 0x0E, 0x10, 0x11, 0x12, 0x13, 0x14]

    /// Absolute setup offsets that are never written.
    public static func isProtected(section: UInt8, offset: Int) -> Bool {
        switch section {
        case 0x00: return !Emagic.globalWritable.contains(offset)                       // everything but the LEDs
        case 0x01: return (0x30..<0x38).contains(offset)                                 // Unitor8 / AMT8 box ID tag
        case 0x04: return (0x60..<0x68).contains(offset) || Emagic.mt4ProtectedTail.contains(offset)   // MT4 tag, tail
        default: return false
        }
    }

    static func reason(section: UInt8, offset: Int) -> String {
        switch section {
        case 0x00: return "Global section: only the LED bytes 07 and 08 may be written"
        case 0x04 where Emagic.mt4ProtectedTail.contains(offset): return "MT4 Global: bytes 7D–7F are unknown and never written"
        default: return String(format: "section %02X offset %02X holds the box ID tag and is never written", section, offset)
        }
    }

    /// Throws unless `m` is safe to send.
    public static func check(_ m: [UInt8]) throws {
        guard Codec.isEmagic(m), m[6] == 0x00 else { throw UnitorError.refused("not an emagic configuration message") }
        let cmd = m[5], a = m[7]
        guard allowedCommands.contains(cmd) else {
            throw UnitorError.refused(String(format: "command %02X is never sent (firmware, renumbering or unknown)", cmd))
        }
        guard m.dropFirst(1).dropLast(1).allSatisfy({ $0 <= 0x7F }) else { throw UnitorError.refused("data byte > 0x7F") }
        let payload = Array(m[8..<(m.count - 1)])
        switch cmd {
        case Emagic.patchWrite:
            guard a != Emagic.allBoxes, a & 0x47 == 0 else { throw UnitorError.refused("a patch write must address one box as box << 3") }
            guard payload.count == 18, payload[0] < 32 else { throw UnitorError.refused("malformed patch write") }
        case Emagic.setupWrite:
            guard a != Emagic.allBoxes, a & 0x47 == 0 else { throw UnitorError.refused("a setup write must address one box as box << 3") }
            guard payload.count >= 5 else { throw UnitorError.refused("malformed setup write") }
            let section = payload[0], offset = Int(payload[1]), count = Int(payload[2]) + 1
            guard let s = Section.all[section] else { throw UnitorError.refused(String(format: "unknown section %02X", section)) }
            guard payload.count == 3 + 2 * count, s.offset <= offset, offset + count <= s.offset + s.size else {
                throw UnitorError.refused("setup write outside its section, or the wrong length")
            }
            if let bad = (offset..<(offset + count)).first(where: { isProtected(section: section, offset: $0) }) {
                throw UnitorError.refused(reason(section: section, offset: bad))
            }
        default:
            break
        }
    }
}

// MARK: - Replies

public struct VersionInfo: Equatable, Sendable, Codable {
    public let box: Int
    public let model: Model
    public let rom: Bool
    public let firmware: String   // "2.04"

    public static func parse(_ msg: [UInt8]) throws -> VersionInfo {
        let (cmd, a, p) = try Codec.parse(msg)
        guard cmd == Emagic.versionReply, p.count == 3, let digits = String(bytes: p, encoding: .ascii) else {
            throw UnitorError.protocolError("not a version reply: \(hex(msg))")
        }
        let (box, code, rom) = Codec.splitAddr(a)
        guard let model = Model(code: code) else { throw UnitorError.protocolError("unknown model code \(code)") }
        return VersionInfo(box: box, model: model, rom: rom, firmware: "\(digits.prefix(1)).\(digits.dropFirst())")
    }
}

public struct PatchData: Equatable, Sendable {
    public let box: Int
    public let patch: Int
    /// 8 bytes; byte o = inputs feeding output o+1, bit i = input i+1.
    public let routing: [UInt8]

    public static func parse(_ msg: [UInt8]) throws -> PatchData {
        let (cmd, a, p) = try Codec.parse(msg)
        guard cmd == Emagic.patchReply, p.count == 18 else { throw UnitorError.protocolError("not a patch reply: \(hex(msg))") }
        return PatchData(box: Codec.splitAddr(a).box, patch: Int(p[0]), routing: try Codec.denibblize(Array(p[2...])))
    }
}

public struct SetupData: Equatable, Sendable {
    public let box: Int
    public let section: UInt8
    public let offset: Int
    public let data: [UInt8]

    public static func parse(_ msg: [UInt8]) throws -> SetupData {
        let (cmd, a, p) = try Codec.parse(msg)
        guard cmd == Emagic.setupReply, p.count >= 3 else { throw UnitorError.protocolError("not a setup reply: \(hex(msg))") }
        let section = p[0] & 0x3F           // click replies set 0x40 on the section byte
        let count = Int(p[2]) + 1
        let data = try Codec.denibblize(Array(p[3...]))
        guard data.count == count else { throw UnitorError.protocolError("setup reply length \(data.count) ≠ \(count)") }
        return SetupData(box: Codec.splitAddr(a).box, section: section, offset: Int(p[1]), data: data)
    }

    /// The byte at absolute `offset`, if this reply covers it.
    public subscript(absolute offset: Int) -> UInt8? {
        let i = offset - self.offset
        return data.indices.contains(i) ? data[i] : nil
    }
}

// MARK: - Helpers

public enum Routing {
    /// output (1-based) → inputs (1-based).
    public static func inputs(of routing: [UInt8], output: Int) -> [Int] {
        (0..<8).filter { routing[output - 1] >> $0 & 1 == 1 }.map { $0 + 1 }
    }

    public static func isRouted(_ routing: [UInt8], input: Int, output: Int) -> Bool {
        routing[output - 1] >> (input - 1) & 1 == 1
    }

    /// Per output byte, the input bits a model actually has (nil = all 8 × 8). The MT4 has 2 inputs and 4 outputs.
    public static func visibleMask(for model: Model) -> [UInt8]? {
        guard model == .mt4 else { return nil }
        return (0..<8).map { $0 < model.outputs ? UInt8((1 << model.inputs) - 1) : 0 }
    }

    /// `new` with only the bits the model has; everything else kept from `current`.
    public static func masked(_ new: [UInt8], current: [UInt8], model: Model) -> [UInt8] {
        guard let mask = visibleMask(for: model) else { return new }
        return (0..<8).map { (new[$0] & mask[$0]) | (current[$0] & ~mask[$0]) }
    }

    public static func toggled(_ routing: [UInt8], input: Int, output: Int) -> [UInt8] {
        var r = routing
        r[output - 1] ^= UInt8(1 << (input - 1))
        return r
    }
}

public enum BoxTag {
    public static func read(_ section: SetupData?, model: Model) -> String? {
        guard let section else { return nil }
        let start = model.tagLocation.offset - section.offset
        guard start >= 0, start + Emagic.tagLength <= section.data.count else { return nil }
        let raw = Array(section.data[start..<(start + Emagic.tagLength)])
        guard raw.prefix(2) == [0x4D, 0x46],                                         // "MF"
              raw.dropFirst(2).allSatisfy({ "0123456789ABCDEF".utf8.contains($0) }) else { return nil }
        return String(bytes: raw, encoding: .ascii)
    }
}

/// Patch Change (Program Change patch select): bit7 on, bits6–4 input, bits3–0 channel.
public struct ProgramChangeSelect: Equatable, Sendable {
    public let raw: UInt8
    public var enabled: Bool { raw & 0x80 != 0 }
    public var input: Int { Int((raw >> 4) & 0x07) + 1 }
    public var channel: Int { Int(raw & 0x0F) + 1 }
    /// 0xFF is the factory value; whether it means "on, In 8, channel 16" or "off" is unverified.
    public var isFactory: Bool { raw == 0xFF }
}

/// LED brightness: one-hot, 0 = off, level n = 1 << (n−1).
public enum LEDLevel {
    public static func decode(_ b: UInt8) -> Int? {
        if b == 0 { return 0 }
        guard b.nonzeroBitCount == 1 else { return nil }
        return b.trailingZeroBitCount + 1
    }
}
