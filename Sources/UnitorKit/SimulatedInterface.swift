// A pretend emagic interface: answers requests and applies writes like the real boxes do, from memory.
// Used by the tests, and by the app's demo mode so it can be explored without hardware.

import Foundation

public final class SimulatedInterface: SysExTransport, @unchecked Sendable {
    public struct Box {
        public var model: Model
        public var firmware: String
        public var patches: [[UInt8]]
        public var memory: [UInt8: [UInt8]]   // section → bytes, indexed from the section's own offset

        public init(model: Model, firmware: String, tag: String? = nil) {
            self.model = model
            self.firmware = firmware
            self.patches = Array(repeating: Array(Emagic.factoryPatch), count: Emagic.patchCount)
            self.memory = [:]
            for s in model.sections {
                let sec = Section.all[s]!
                var bytes = [UInt8](repeating: 0, count: sec.size)
                switch s {
                case 0x00: bytes[0x07] = 0x10; bytes[0x08] = 0x10   // LEDs at level 5
                case 0x01, 0x02:
                    for i in 0..<16 { bytes[i] = Emagic.factoryFilter }
                    if s == 0x02 { bytes[0x11] = 0xFF }
                case 0x04: bytes[0x01] = 0x9F; bytes[0x3D] = 0x03; bytes[0x3E] = 0x47; bytes[0x3F] = 0x10
                default: break
                }
                memory[s] = bytes
            }
            if let tag, tag.utf8.count == Emagic.tagLength {
                let loc = model.tagLocation
                let base = Section.all[loc.section]!.offset
                for (i, c) in tag.utf8.enumerated() { memory[loc.section]![loc.offset - base + i] = c }
            }
        }
    }

    public var boxes: [Box]
    /// Every message received, for tests.
    public private(set) var received: [[UInt8]] = []
    /// When true, the interface ignores everything (to test timeouts).
    public var silent = false
    /// Patch writes to this (box, patch) are stored wrongly (to test read-back verification).
    public var corruptWrites: Set<[Int]> = []
    private let lock = NSLock()

    public init(boxes: [Box]) { self.boxes = boxes }

    /// A demo rig: an AMT8 with a Unitor8 chained behind it.
    public static func demo() -> SimulatedInterface {
        var amt = Box(model: .amt8, firmware: "2.04", tag: "MF1A2B3C")
        amt.patches[1] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80]   // preset 2: In n → Out n
        amt.patches[2] = [0x03, 0x03, 0, 0, 0x0C, 0x0C, 0, 0]
        return SimulatedInterface(boxes: [amt, Box(model: .unitor8, firmware: "1.29")])
    }

    /// Patch requests for these (box, patch) get no reply (to test incomplete reads).
    public var unansweredPatches: Set<[Int]> = []
    /// Setup requests for these (box, section) get no reply.
    public var unansweredSections: Set<[Int]> = []

    public func send(_ message: [UInt8]) throws { try Guard.check(message); _ = handle(message) }

    public func send(_ message: [UInt8], permit: Guard.Permit) throws { try Guard.check(message, permit: permit); _ = handle(message) }

    public func request(_ message: [UInt8], timeout: TimeInterval, match: @escaping ([UInt8]) -> Bool) throws -> [UInt8]? {
        try Guard.check(message)        // same rule as the real transport
        return handle(message).first(where: match)
    }

    /// Apply a message and return the replies.
    private func handle(_ m: [UInt8]) -> [[UInt8]] {
        lock.lock(); defer { lock.unlock() }
        received.append(m)
        guard !silent, Codec.isEmagic(m), m[6] == 0 else { return [] }
        let cmd = m[5], a = m[7]
        let payload = Array(m[8..<(m.count - 1)])
        let box = Int((a >> 3) & 0x07)
        guard a != Emagic.allBoxes || cmd == Emagic.scan || cmd == Emagic.patchSelect else { return [] }
        guard a == Emagic.allBoxes || boxes.indices.contains(box) else { return [] }
        func reply(_ c: UInt8, _ p: [UInt8]) -> [UInt8] {
            Emagic.header + [c, 0x00, UInt8(box << 3) | modelCode(boxes[box].model)] + p + [0xF7]
        }
        switch cmd {
        case Emagic.version:
            return [reply(Emagic.versionReply, Array(boxes[box].firmware.replacingOccurrences(of: ".", with: "").utf8))]
        case Emagic.patchRequest:
            let n = Int(payload[0])
            if unansweredPatches.contains([box, n]) { return [] }
            return [reply(Emagic.patchReply, [payload[0], 0] + Codec.nibblize(boxes[box].patches[n]))]
        case Emagic.patchWrite:
            let n = Int(payload[0])
            guard let routing = try? Codec.denibblize(Array(payload[2...])) else { return [] }
            boxes[box].patches[n] = corruptWrites.contains([box, n]) ? routing.map { $0 ^ 0x01 } : routing
            return []
        case Emagic.setupRequest:
            let s = payload[0]
            if unansweredSections.contains([box, Int(s)]) { return [] }
            guard let sec = Section.all[s], let mem = boxes[box].memory[s] else { return [] }
            let sectionByte = s == 0x03 ? s | 0x40 : s
            return [reply(Emagic.setupReply, [sectionByte, UInt8(sec.offset), UInt8(sec.size - 1)] + Codec.nibblize(mem))]
        case Emagic.setupWrite:
            let s = payload[0], off = Int(payload[1]), count = Int(payload[2]) + 1
            guard let sec = Section.all[s], boxes[box].memory[s] != nil,
                  let data = try? Codec.denibblize(Array(payload[3...])), data.count == count else { return [] }
            for (i, v) in data.enumerated() { boxes[box].memory[s]![off - sec.offset + i] = v }
            return []
        default:
            return []
        }
    }

    private func modelCode(_ m: Model) -> UInt8 { m == .unitor8 ? 0 : (m == .amt8 ? 1 : 2) }

    /// Change a byte behind the app's back (another app, or the front panel), for tests.
    public func externallySet(box: Int, patch: Int, routing: [UInt8]) {
        lock.lock(); boxes[box].patches[patch] = routing; lock.unlock()
    }
}
