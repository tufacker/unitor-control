// Finding emagic interfaces in Core MIDI and talking to them.
//
// Apple's EmagicUSBMIDIDriver (driver owner com.apple.unitorMIDIDriver) passes SysEx both ways through the
// box's ordinary endpoints, so no driver work is needed. Configuration messages go to any destination of the
// box; replies come back on its Port 1 source (we listen on all of them). Endpoint names are often renamed by
// the user, so devices are found by driver owner, not by name.

import CoreMIDI
import Foundation

public struct EmagicDevice: Identifiable, Hashable, Sendable {
    public let id: MIDIUniqueID
    public let name: String
    public let offline: Bool
    /// Core MIDI's USB location, if reported. Changes when the box moves to another USB port.
    public let usbLocation: Int32?
    /// Display names of the device's ports (one per jack), in order.
    public let portNames: [String]
    public let destinationCount: Int
}

public enum EmagicDriver {
    public static let owner = "com.apple.unitorMIDIDriver"
}

public final class CoreMIDIHub: @unchecked Sendable {
    public static let shared = CoreMIDIHub()

    private var client = MIDIClientRef()
    private var outPort = MIDIPortRef()
    private var inPort = MIDIPortRef()
    private let lock = NSLock()
    private var inboxes: [MIDIEndpointRef: ReplyInbox] = [:]
    /// The open transport for each device, so opening one twice shares it instead of the second taking over (and
    /// on closing, cutting off) the first one's sources.
    private var openTransports: [MIDIUniqueID: WeakTransport] = [:]
    private struct WeakTransport { weak var value: CoreMIDITransport? }
    private var started = false
    /// Called (on an arbitrary thread) when Core MIDI's setup changes: devices added, removed or renamed.
    /// Set it before `start()`; it isn't meant to change afterwards.
    public var onSetupChanged: (@Sendable () -> Void)?

    private init() {}

    public func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        var status = MIDIClientCreateWithBlock("Unitor Control" as CFString, &client) { [weak self] note in
            if note.pointee.messageID == .msgSetupChanged { self?.onSetupChanged?() }
        }
        guard status == noErr else { throw UnitorError.protocolError("Core MIDI client: error \(status)") }
        status = MIDIOutputPortCreate(client, "out" as CFString, &outPort)
        guard status == noErr else { throw UnitorError.protocolError("Core MIDI output port: error \(status)") }
        status = MIDIInputPortCreateWithBlock(client, "in" as CFString, &inPort) { [weak self] list, srcRef in
            guard let self, let srcRef else { return }
            let source = MIDIEndpointRef(UInt(bitPattern: srcRef))
            self.lock.lock(); let inbox = self.inboxes[source]; self.lock.unlock()
            guard let inbox else { return }
            let offset = MemoryLayout<MIDIPacket>.offset(of: \.data)!
            for packet in list.unsafeSequence() {
                let count = Int(packet.pointee.length)
                inbox.receive(UnsafeRawBufferPointer(start: UnsafeRawPointer(packet) + offset, count: count), from: UInt(source))
            }
        }
        guard status == noErr else { throw UnitorError.protocolError("Core MIDI input port: error \(status)") }
        started = true
    }

    /// Every device Apple's emagic driver owns, online or not.
    public func devices() -> [EmagicDevice] {
        (0..<MIDIGetNumberOfDevices()).compactMap { i in
            let dev = MIDIGetDevice(i)
            guard string(dev, kMIDIPropertyDriverOwner) == EmagicDriver.owner else { return nil }
            let entities = (0..<MIDIDeviceGetNumberOfEntities(dev)).map { MIDIDeviceGetEntity(dev, $0) }
            let ports = entities.map { e -> String in
                let ep = MIDIEntityGetNumberOfDestinations(e) > 0 ? MIDIEntityGetDestination(e, 0) : MIDIEntityGetSource(e, 0)
                return string(ep, kMIDIPropertyDisplayName) ?? string(e, kMIDIPropertyName) ?? "?"
            }
            let dests = entities.reduce(0) { $0 + MIDIEntityGetNumberOfDestinations($1) }
            var loc: Int32 = 0
            let hasLoc = MIDIObjectGetIntegerProperty(dev, "USBLocationID" as CFString, &loc) == noErr   // set by USB MIDI drivers
            return EmagicDevice(id: integer(dev, kMIDIPropertyUniqueID) ?? 0,
                                name: string(dev, kMIDIPropertyName) ?? "emagic interface",
                                offline: integer(dev, kMIDIPropertyOffline) == 1,
                                usbLocation: hasLoc ? loc : nil,
                                portNames: ports, destinationCount: dests)
        }
    }

    /// A transport to one device: sends on its first online destination, listens on all its sources.
    public func open(_ device: EmagicDevice) throws -> CoreMIDITransport {
        try start()
        lock.lock()
        if let existing = openTransports[device.id]?.value { lock.unlock(); return existing }
        lock.unlock()
        guard let dev = (0..<MIDIGetNumberOfDevices()).map(MIDIGetDevice).first(where: { integer($0, kMIDIPropertyUniqueID) == device.id }) else {
            throw UnitorError.protocolError("\(device.name) is no longer connected")
        }
        let destination = firstOnlineDestination(dev)
        let sources = (0..<MIDIDeviceGetNumberOfEntities(dev)).map({ MIDIDeviceGetEntity(dev, $0) }).flatMap { e in
            (0..<MIDIEntityGetNumberOfSources(e)).map { MIDIEntityGetSource(e, $0) }
        }
        guard destination != 0 else { throw UnitorError.protocolError("\(device.name) has no online MIDI destination") }
        let inbox = ReplyInbox()
        lock.lock()
        for s in sources { inboxes[s] = inbox }
        lock.unlock()
        // The connection's refCon is the source endpoint itself, so the input callback can tell which box sent it.
        for s in sources { MIDIPortConnectSource(inPort, s, UnsafeMutableRawPointer(bitPattern: UInt(s))) }
        let t = CoreMIDITransport(hub: self, destination: destination, sources: sources, inbox: inbox)
        lock.lock(); openTransports[device.id] = WeakTransport(value: t); lock.unlock()
        return t
    }

    /// Works around Apple's emagic driver. Right after an MT4 is plugged in, it receives requests but its replies
    /// don't reach Core MIDI until another emagic interface has been talked to (seen on both of the project's
    /// MT4s, PROTOCOL.md §6). This sends a version request — a read — to every other online emagic interface and
    /// gives the replies a moment. It doesn't open a transport, so transports already open stay as they are.
    public func wakeDriver(except device: EmagicDevice) {
        guard (try? start()) != nil, let request = try? Codec.versionRequest(box: 0),
              (try? Guard.check(request)) != nil else { return }
        var sent = false
        for i in 0..<MIDIGetNumberOfDevices() {
            let dev = MIDIGetDevice(i)
            guard string(dev, kMIDIPropertyDriverOwner) == EmagicDriver.owner,
                  integer(dev, kMIDIPropertyUniqueID) != device.id,
                  integer(dev, kMIDIPropertyOffline) != 1 else { continue }
            let destination = firstOnlineDestination(dev)
            if destination != 0, (try? send(request, to: destination)) != nil { sent = true }
        }
        if sent { Thread.sleep(forTimeInterval: 0.4) }
    }

    private func firstOnlineDestination(_ dev: MIDIDeviceRef) -> MIDIEndpointRef {
        for e in (0..<MIDIDeviceGetNumberOfEntities(dev)).map({ MIDIDeviceGetEntity(dev, $0) }) {
            for d in (0..<MIDIEntityGetNumberOfDestinations(e)).map({ MIDIEntityGetDestination(e, $0) })
            where integer(d, kMIDIPropertyOffline) != 1 { return d }
        }
        return 0
    }

    /// Called as a transport goes away. Only undoes what is still that transport's own: a newer transport for the
    /// same device may already have taken the sources over.
    fileprivate func close(sources: [MIDIEndpointRef], inbox: ReplyInbox) {
        lock.lock(); defer { lock.unlock() }
        for s in sources where inboxes[s] === inbox {
            MIDIPortDisconnectSource(inPort, s)
            inboxes[s] = nil
        }
    }

    fileprivate func send(_ message: [UInt8], to destination: MIDIEndpointRef) throws {
        let size = 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { buffer.deallocate() }
        let list = buffer.bindMemory(to: MIDIPacketList.self, capacity: 1)
        var packet = MIDIPacketListInit(list)
        packet = MIDIPacketListAdd(list, size, packet, 0, message.count, message)
        let status = MIDISend(outPort, destination, list)
        guard status == noErr else { throw UnitorError.protocolError("MIDISend failed: \(status)") }
    }

    private func string(_ obj: MIDIObjectRef, _ key: CFString) -> String? {
        var s: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(obj, key, &s) == noErr else { return nil }
        return s?.takeRetainedValue() as String?
    }

    private func integer(_ obj: MIDIObjectRef, _ key: CFString) -> Int32? {
        var v: Int32 = 0
        return MIDIObjectGetIntegerProperty(obj, key, &v) == noErr ? v : nil
    }
}

public final class CoreMIDITransport: SysExTransport, @unchecked Sendable {
    private let hub: CoreMIDIHub
    private let destination: MIDIEndpointRef
    private let sources: [MIDIEndpointRef]
    private let inbox: ReplyInbox
    private let serial = NSLock()     // one request at a time per box

    fileprivate init(hub: CoreMIDIHub, destination: MIDIEndpointRef, sources: [MIDIEndpointRef], inbox: ReplyInbox) {
        self.hub = hub; self.destination = destination; self.sources = sources; self.inbox = inbox
    }

    deinit { hub.close(sources: sources, inbox: inbox) }

    public func send(_ message: [UInt8]) throws {
        try Guard.check(message)          // PROTOCOL.md §8, whoever built the message
        try hub.send(message, to: destination)
    }

    public func send(_ message: [UInt8], permit: Guard.Permit) throws {
        try Guard.check(message, permit: permit)
        serial.lock(); defer { serial.unlock() }
        try hub.send(message, to: destination)
    }

    public func request(_ message: [UInt8], timeout: TimeInterval, match: @escaping ([UInt8]) -> Bool) throws -> [UInt8]? {
        serial.lock(); defer { serial.unlock() }
        inbox.clear()
        try send(message)
        return inbox.wait(timeout: timeout, match: match)
    }
}
