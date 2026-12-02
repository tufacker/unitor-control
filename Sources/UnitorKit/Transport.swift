// Sending SysEx to an emagic box and waiting for its reply.
//
// `SysExTransport` is what everything else talks to: CoreMIDITransport for real hardware, and a simulated box in
// the tests. Calls block, so run them off the main thread.

import Foundation

public protocol SysExTransport: AnyObject {
    /// Send one complete SysEx message.
    func send(_ message: [UInt8]) throws
    /// Send `message`, then wait up to `timeout` seconds for an incoming emagic message that `match` accepts.
    /// Returns nil on timeout.
    func request(_ message: [UInt8], timeout: TimeInterval, match: @escaping ([UInt8]) -> Bool) throws -> [UInt8]?
    /// Send the one message a `Guard.Permit` was made for (a box's first ID tag; see `Tagging`).
    func send(_ message: [UInt8], permit: Guard.Permit) throws
}

public extension SysExTransport {
    /// Send and give the box `settle` seconds before the next message (EEPROM writes need a moment).
    func fire(_ message: [UInt8], settle: TimeInterval) throws {
        _ = try request(message, timeout: settle, match: { _ in false })
    }
}

/// Collects complete emagic SysEx messages arriving from a box, for one request at a time.
/// Each source (port) gets its own assembly buffer, so traffic on one port can't corrupt a reply on another.
public final class ReplyInbox: @unchecked Sendable {
    private let condition = NSCondition()
    private var messages: [[UInt8]] = []
    private var partial: [UInt: [UInt8]] = [:]

    public init() {}

    /// Feed raw MIDI bytes as they arrive from `source`; complete emagic SysEx messages are kept.
    /// Real-time bytes (F8–FF) may legally appear inside SysEx and are skipped; any other status byte ends an
    /// unfinished message, which is dropped.
    public func receive(_ bytes: some Sequence<UInt8>, from source: UInt = 0) {
        condition.lock()
        defer { condition.unlock() }
        var buf = partial[source] ?? []
        for b in bytes {
            if b >= 0xF8 { continue }
            if b == 0xF0 { buf = [b]; continue }
            guard !buf.isEmpty else { continue }
            if b == 0xF7 {
                buf.append(b)
                if Codec.isEmagic(buf) { messages.append(buf); condition.broadcast() }
                buf = []
            } else if b >= 0x80 {
                buf = []                    // another status byte: the SysEx was cut short
            } else {
                buf.append(b)
            }
        }
        partial[source] = buf
    }

    public func clear() {
        condition.lock(); messages.removeAll(); partial.removeAll(); condition.unlock()
    }

    /// Wait for the first message `match` accepts; earlier non-matching messages are dropped.
    public func wait(timeout: TimeInterval, match: ([UInt8]) -> Bool) -> [UInt8]? {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let i = messages.firstIndex(where: match) {
                let m = messages[i]
                messages.removeFirst(i + 1)
                return m
            }
            if !condition.wait(until: deadline) { return nil }
        }
    }
}

/// Reply matchers: command, the box it came from, and (for patch / setup replies) which patch or section.
public enum Match {
    public static func reply(_ cmd: UInt8, box: Int, first: UInt8? = nil) -> ([UInt8]) -> Bool {
        { r in
            guard Codec.isEmagic(r), r.count > 8, r[5] == cmd, Int((r[7] >> 3) & 0x07) == box else { return false }
            guard let first else { return true }
            return r.count > 9 && (r[8] & 0x3F) == first
        }
    }
}
