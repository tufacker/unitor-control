// unitor-sx — send emagic SysEx to one emagic destination and print the replies. For research.
// usage: unitor-sx "<destination display name>" "<hex msg>" ["<hex msg>" ...]
//
// Every message passes UnitorKit's Guard first (PROTOCOL.md §8), exactly as in the app: only the known commands,
// never to every box at once, never a firmware, renumber or tag write, never a protected byte. Anything the
// guard refuses is not sent, and nothing after it is either. There is no override.
import CoreMIDI
import Foundation
import UnitorKit

func name(_ obj: MIDIObjectRef) -> String {
    var s: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(obj, kMIDIPropertyDisplayName, &s)
    return (s?.takeRetainedValue() as String?) ?? "?"
}
func owner(_ ep: MIDIEndpointRef) -> MIDIDeviceRef {
    var ent = MIDIEntityRef(); MIDIEndpointGetEntity(ep, &ent)
    var dev = MIDIDeviceRef(); MIDIEntityGetDevice(ent, &dev)
    return dev
}
func isEmagic(_ ep: MIDIEndpointRef) -> Bool {
    var s: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(owner(ep), kMIDIPropertyDriverOwner, &s)
    return ((s?.takeRetainedValue() as String?) ?? "").contains("unitorMIDIDriver")
}

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: unitor-sx <dest name> <hex>..."); exit(1) }

// Parse and check every message before opening anything, so a typo can't send half a list.
func strictHex(_ s: String) -> [UInt8]? {
    let parts = s.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" })
    let out = parts.compactMap { p in p.count <= 2 ? UInt8(p, radix: 16) : nil }
    return out.count == parts.count && !out.isEmpty ? out : nil
}
var messages: [[UInt8]] = []
for h in args[2...] {
    guard let msg = strictHex(h) else { print("not hex bytes: \(h)"); exit(1) }
    do { try Guard.check(msg) } catch { print("refused \(hex(msg)): \(error)"); exit(1) }
    messages.append(msg)
}

var client = MIDIClientRef()
MIDIClientCreateWithBlock("unitor-sx" as CFString, &client, nil)

// Reassemble SysEx across packets, per source.
var buf: [UInt8] = []
let lock = NSLock()
var inPort = MIDIPortRef()
MIDIInputPortCreateWithBlock(client, "in" as CFString, &inPort) { list, _ in
    for p in list.unsafeSequence() {
        let off = MemoryLayout<MIDIPacket>.offset(of: \.data)!
        let bytes = Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(p) + off, count: Int(p.pointee.length)))
        lock.lock()
        for b in bytes {
            if b == 0xF0 { buf = [b] } else if !buf.isEmpty { buf.append(b) }
            if b == 0xF7, !buf.isEmpty {
                if buf.count > 4, buf[1...3] == [0x00, 0x20, 0x31] || buf[1...3] == [0x00, 0x00, 0x33] {
                    print("<- \(hex(buf))")
                }
                buf = []
            }
        }
        lock.unlock()
    }
}

var dest: MIDIEndpointRef = 0
for i in 0..<MIDIGetNumberOfDestinations() {
    let d = MIDIGetDestination(i)
    if isEmagic(d), name(d) == args[1] { dest = d }
}
guard dest != 0 else { print("destination not found: \(args[1])"); exit(1) }
// Listen on every source of the same device (replies come back on Port 1).
let dev = owner(dest)
for i in 0..<MIDIGetNumberOfSources() {
    let s = MIDIGetSource(i)
    if owner(s) == dev { MIDIPortConnectSource(inPort, s, nil) }
}

var outPort = MIDIPortRef()
MIDIOutputPortCreate(client, "out" as CFString, &outPort)

for msg in messages {
    print("-> \(hex(msg))")
    var pl = MIDIPacketList()
    let p = MIDIPacketListInit(&pl)
    _ = MIDIPacketListAdd(&pl, MemoryLayout<MIDIPacketList>.size, p, 0, msg.count, msg)
    MIDISend(outPort, dest, &pl)
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
}
RunLoop.current.run(until: Date().addingTimeInterval(1))
