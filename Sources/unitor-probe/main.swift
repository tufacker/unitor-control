// Probe emagic USB MIDI boxes via CoreMIDI.
// Lists emagic endpoints, sends the "get version" SysEx (same one the Linux driver
// sends on every open) to each destination, and prints any SysEx that comes back.
import CoreMIDI
import Foundation

func name(_ obj: MIDIObjectRef) -> String {
    var s: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(obj, kMIDIPropertyDisplayName, &s)
    return (s?.takeRetainedValue() as String?) ?? "?"
}

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

var client = MIDIClientRef()
MIDIClientCreateWithBlock("emagic-probe" as CFString, &client, nil)

var inPort = MIDIPortRef()
MIDIInputPortCreateWithProtocol(client, "in" as CFString, ._1_0, &inPort) { list, src in
    let srcName = src.map { Unmanaged<NSString>.fromOpaque($0).takeUnretainedValue() as String } ?? "?"
    var bytes: [UInt8] = []
    for pkt in list.unsafeSequence() {
        let words = pkt.words()
        for w in words {
            // UMP type 3 = 7-bit SysEx data (up to 6 bytes per packet)
            guard (w >> 28) == 0x3 else { continue }
        }
        // Easier: decode the whole packet
        let ws = Array(words)
        var i = 0
        while i < ws.count {
            let w0 = ws[i]
            if (w0 >> 28) == 0x3, i + 1 < ws.count {
                let status = (w0 >> 20) & 0xF, n = Int((w0 >> 16) & 0xF)
                let w1 = ws[i + 1]
                let raw: [UInt8] = [UInt8((w0 >> 8) & 0xFF), UInt8(w0 & 0xFF),
                                    UInt8(w1 >> 24), UInt8((w1 >> 16) & 0xFF),
                                    UInt8((w1 >> 8) & 0xFF), UInt8(w1 & 0xFF)]
                if status == 0 || status == 1 { bytes.append(0xF0) }
                bytes += raw.prefix(n)
                if status == 0 || status == 3 { bytes.append(0xF7) }
                i += 2
            } else { i += 1 }
        }
    }
    if !bytes.isEmpty { print("  <- [\(srcName)] \(hex(bytes))") }
}

let emagic = { (n: String) in ["unitor", "amt8", "mt4", "emagic"].contains { n.lowercased().contains($0) } }

func driverOwner(_ ep: MIDIEndpointRef) -> String {
    var ent = MIDIEntityRef(); MIDIEndpointGetEntity(ep, &ent)
    var dev = MIDIDeviceRef(); MIDIEntityGetDevice(ent, &dev)
    var s: Unmanaged<CFString>?
    MIDIObjectGetStringProperty(dev, kMIDIPropertyDriverOwner, &s)
    let owner = (s?.takeRetainedValue() as String?) ?? ""
    return owner + " / " + name(dev)
}
func isEmagic(_ ep: MIDIEndpointRef) -> Bool { driverOwner(ep).contains("unitorMIDIDriver") }
print("Sources:")
for i in 0..<MIDIGetNumberOfSources() {
    let s = MIDIGetSource(i); let n = name(s)
    guard isEmagic(s) else { continue }
    print("  \(n)")
    let ctx = Unmanaged.passRetained(n as NSString).toOpaque()
    MIDIPortConnectSource(inPort, s, ctx)
}

var outPort = MIDIPortRef()
MIDIOutputPortCreate(client, "out" as CFString, &outPort)

let versionReq: [UInt8] = [0xF0, 0x00, 0x20, 0x31, 0x64, 0x0B, 0x00, 0x00, 0xF7]

print("Destinations (sending version request):")
for i in 0..<MIDIGetNumberOfDestinations() {
    let d = MIDIGetDestination(i); let n = name(d)
    guard isEmagic(d) else { continue }
    print("  -> \(n)   [\(driverOwner(d))]")
    var pl = MIDIPacketList()
    let p = MIDIPacketListInit(&pl)
    _ = MIDIPacketListAdd(&pl, MemoryLayout<MIDIPacketList>.size, p, 0, versionReq.count, versionReq)
    MIDISend(outPort, d, &pl)
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
}

RunLoop.current.run(until: Date().addingTimeInterval(2))
print("done")
