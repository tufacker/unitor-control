// The app's state: interfaces, what was read from them, unsent edits, and the actions that read and write.
// Talking to a box blocks for a second or two, so it runs off the main thread; results come back here.

import AppKit
import Foundation
import Observation
import UnitorKit

/// One interface in the sidebar: real hardware or the built-in simulation.
struct InterfaceItem: Identifiable, Hashable {
    let id: String
    let name: String
    let device: EmagicDevice?        // nil = the demo
    var isDemo: Bool { device == nil }
    var offline: Bool { device?.offline ?? false }
    var portNames: [String] {
        device?.portNames ?? ["Poly Synth", "Bass Synth", "Drum Machine", "Sampler", "Lead Synth", "Effects Rack", "Keyboard", "Sequencer"]
    }
}

/// What we know about one interface.
struct InterfaceState {
    var boxes: [BoxState] = []
    var readAt: Date?
    var error: String?
    var notice: String?               // success or information, shown until the next action
    var draft = Draft()
}

@MainActor @Observable
final class AppModel {
    var interfaces: [InterfaceItem] = []
    var selection: InterfaceItem.ID?
    var selectedBox = 0
    var selectedPreset = 0
    var filterSection: UInt8 = 0x01          // 01 Computer Mode, 02 Patch Mode (standalone)
    var states: [InterfaceItem.ID: InterfaceState] = [:]
    var busy: String?                         // what's running, shown as a progress line
    var review: ReviewRequest?
    var clipboard: [UInt8]?

    struct ReviewRequest: Identifiable {
        let id = UUID()
        let title: String
        let items: [WriteItem]
    }

    @ObservationIgnored private var transports: [InterfaceItem.ID: SysExTransport] = [:]
    @ObservationIgnored private let demo = SimulatedInterface.demo()

    init() {
        CoreMIDIHub.shared.onSetupChanged = { [weak self] in
            Task { @MainActor in self?.reloadInterfaces() }
        }
        try? CoreMIDIHub.shared.start()
        reloadInterfaces()
        if let first = interfaces.first(where: { !$0.offline }) ?? interfaces.first {
            select(first.id)
        }
    }

    // MARK: - Interfaces

    func reloadInterfaces() {
        // UNITOR_DEMO_ONLY=1 hides real hardware (for screenshots and demos).
        let demoOnly = ProcessInfo.processInfo.environment["UNITOR_DEMO_ONLY"] == "1"
        let hardware = demoOnly ? [] : CoreMIDIHub.shared.devices().map {
            InterfaceItem(id: "dev-\($0.id)", name: $0.name, device: $0)
        }
        interfaces = hardware + [InterfaceItem(id: "demo", name: "Demo (simulated)", device: nil)]
        for gone in transports.keys where !interfaces.contains(where: { $0.id == gone }) { transports[gone] = nil }
    }

    var current: InterfaceItem? { interfaces.first { $0.id == selection } }
    var state: InterfaceState { selection.flatMap { states[$0] } ?? InterfaceState() }
    var boxes: [BoxState] { state.boxes }
    var box: BoxState? { boxes.first { $0.box == selectedBox } ?? boxes.first }
    var canAct: Bool { busy == nil && review == nil }

    func select(_ id: InterfaceItem.ID?) {
        guard busy == nil else { return }
        selection = id
        selectedBox = 0
        if let id { states[id, default: InterfaceState()].notice = nil }
        if let id, states[id]?.readAt == nil { refresh() }
    }

    private func transport(for item: InterfaceItem) throws -> SysExTransport {
        if let t = transports[item.id] { return t }
        let t: SysExTransport = try item.device.map { try CoreMIDIHub.shared.open($0) } ?? demo
        transports[item.id] = t
        return t
    }

    /// For real interfaces: if box 0 doesn't answer, talk to the other emagic interfaces and ask again
    /// (an MT4 just plugged in can need this; see `CoreMIDIHub.wakeDriver`).
    private static func wake(for item: InterfaceItem) -> (@Sendable () -> Void)? {
        guard let device = item.device else { return nil }
        return { CoreMIDIHub.shared.wakeDriver(except: device) }
    }

    private func setError(_ id: InterfaceItem.ID?, _ message: String) {
        guard let id else { return }
        states[id, default: InterfaceState()].error = message
    }

    private func setNotice(_ id: InterfaceItem.ID?, _ message: String) {
        guard let id else { return }
        states[id, default: InterfaceState()].notice = message
    }

    // MARK: - Reading

    func refresh() {
        guard let item = current, canAct else { return }
        let id = item.id
        states[id, default: InterfaceState()].notice = nil
        busy = "Reading \(item.name)…"
        let transport: SysExTransport
        do { transport = try self.transport(for: item) } catch { fail(id, error); return }
        let wake = Self.wake(for: item)
        Task.detached { [weak self] in
            do {
                let boxes = try Reader.readDevice(transport, wake: wake) { msg in Task { @MainActor in self?.busy = msg } }
                await self?.finishRead(id, boxes)
            } catch {
                await self?.fail(id, error)
            }
        }
    }

    private func finishRead(_ id: InterfaceItem.ID, _ boxes: [BoxState]) {
        var s = states[id] ?? InterfaceState()
        s.boxes = boxes
        s.readAt = Date()
        s.error = boxes.compactMap { b in b.missing.map { "Box \(b.box + 1) didn't return \($0). Read again before writing; writing needs a complete read for its backup." } }.first
        // Drop edits that now match the box (or point at boxes that went away).
        s.draft.routes = s.draft.routes.filter { k, v in boxes.first { $0.box == k.box }?.patches[k.patch].map { $0 != v } ?? false }
        s.draft.bytes = s.draft.bytes.filter { k, v in boxes.first { $0.box == k.box }?.sections[k.section]?[absolute: k.offset].map { $0 != v } ?? false }
        states[id] = s
        if id == selection, !boxes.contains(where: { $0.box == selectedBox }) { selectedBox = boxes.first?.box ?? 0 }
        busy = nil
    }

    private func fail(_ id: InterfaceItem.ID, _ error: Error) {
        setError(id, "\(error)")
        busy = nil
    }

    // MARK: - Editing (draft only; nothing is sent)

    private func mutateDraft(_ f: (inout Draft) -> Void) {
        guard let id = selection, busy == nil else { return }
        f(&states[id, default: InterfaceState()].draft)
    }

    /// The routing shown for a preset: the draft if edited, else what the box has.
    func routing(box: Int, patch: Int) -> [UInt8]? {
        state.draft.routes[.init(box: box, patch: patch)] ?? boxes.first { $0.box == box }?.patches[patch]
    }

    func isEdited(box: Int, patch: Int) -> Bool { state.draft.routes[.init(box: box, patch: patch)] != nil }

    /// Set a preset's routing in the draft. On an MT4 only its 2 inputs × 4 outputs can change; whatever the box
    /// holds in the other bits is kept, so nothing invisible is ever written.
    func setRouting(_ r: [UInt8], box: Int, patch: Int) {
        guard let b = boxes.first(where: { $0.box == box }), let current = b.patches[patch] else { return }
        let routing = Routing.masked(r, current: current, model: b.model)
        mutateDraft { $0.setRouting(routing, box: box, patch: patch, current: current) }
    }

    func toggleRoute(input: Int, output: Int) {
        guard let b = box, let r = routing(box: b.box, patch: selectedPreset) else { return }
        setRouting(Routing.toggled(r, input: input, output: output), box: b.box, patch: selectedPreset)
    }

    /// A byte as shown: the draft if edited, else the box's.
    func byte(section: UInt8, offset: Int) -> UInt8? {
        guard let b = box else { return nil }
        return state.draft.bytes[.init(box: b.box, section: section, offset: offset)] ?? b.sections[section]?[absolute: offset]
    }

    func isEdited(section: UInt8, offset: Int) -> Bool {
        guard let b = box else { return false }
        return state.draft.bytes[.init(box: b.box, section: section, offset: offset)] != nil
    }

    func setByte(_ v: UInt8, section: UInt8, offset: Int) {
        guard let b = box else { return }
        let current = b.sections[section]?[absolute: offset]
        mutateDraft { $0.setByte(v, box: b.box, section: section, offset: offset, current: current) }
    }

    func discardEdits() { mutateDraft { $0 = Draft() } }

    // MARK: - Review and write

    func reviewDraft() {
        guard canAct else { return }
        do {
            let items = try Planner.plan(state.draft, against: boxes)
            guard !items.isEmpty else { discardEdits(); return }
            review = ReviewRequest(title: "Write \(items.count) change\(items.count == 1 ? "" : "s") to \(current?.name ?? "the interface")", items: items)
        } catch { setError(selection, "\(error)") }
    }

    func reviewRestore(from url: URL) {
        guard canAct else { return }
        do {
            let backup = try BackupFile.decode(Data(contentsOf: url))
            let items = try Planner.planRestore(backup, against: boxes, taggedSince: TagLedger.tagsWritten(after: url))
            if items.isEmpty {
                setNotice(selection, "The interface already matches \(url.lastPathComponent) in everything a restore covers; nothing to write.")
                return
            }
            review = ReviewRequest(title: "Restore \(url.lastPathComponent)", items: items)
        } catch { setError(selection, "\(error)") }
    }

    /// Read the whole interface fresh and save it as the backup, then write each item with a check before and a
    /// read-back after, then read everything again. Refuses to write if the fresh read is incomplete.
    func write(_ request: ReviewRequest) {
        guard let item = current else { return }
        let id = item.id
        guard busy == nil else { setError(id, "Something else is still running; nothing was written."); return }
        states[id, default: InterfaceState()].notice = nil
        states[id, default: InterfaceState()].error = nil
        let transport: SysExTransport
        do { transport = try self.transport(for: item) } catch { fail(id, error); return }
        let folder = backupsFolder(for: item, boxes: boxes)
        let wake = Self.wake(for: item)
        let name = item.name
        busy = "Reading for the backup…"
        Task.detached { [weak self] in
            var backupURL: URL?
            var results: [WriteResult] = []
            var problem: Error?
            do {
                let fresh = try Reader.readDevice(transport, wake: wake)
                if let b = fresh.first(where: { !$0.isComplete }) {
                    throw UnitorError.refused("Box \(b.box + 1) didn't return \(b.missing ?? "everything"), so no complete backup could be taken. Nothing was written.")
                }
                backupURL = try BackupStore.save(fresh, in: folder, deviceName: name)
                Task { @MainActor in self?.busy = "Writing…" }
                results = try Planner.apply(request.items, via: transport) { i, _ in
                    Task { @MainActor in self?.busy = "Writing \(i + 1) of \(request.items.count)…" }
                }
            } catch {
                problem = error
            }
            // Whatever happened, show what the boxes hold now.
            let after = try? Reader.readDevice(transport, wake: wake)
            await self?.finishWrite(id, request: request, results: results, problem: problem, backup: backupURL, boxes: after)
        }
    }

    private func finishWrite(_ id: InterfaceItem.ID, request: ReviewRequest, results: [WriteResult], problem: Error?,
                             backup: URL?, boxes: [BoxState]?) {
        // Remove written edits from the draft; anything not written stays for another try.
        for r in results where r.verified {
            switch r.item.target {
            case .patch(let box, let patch, _, _):
                states[id]?.draft.routes[.init(box: box, patch: patch)] = nil
            case .setup(let box, let section, let offset, let before, _):
                for o in offset..<(offset + before.count) { states[id]?.draft.bytes[.init(box: box, section: section, offset: o)] = nil }
            }
        }
        if let boxes { finishRead(id, boxes) } else { busy = nil }
        let written = results.filter(\.verified).count
        let backupNote = backup.map { " The backup taken first is \($0.lastPathComponent)." } ?? ""
        if problem == nil, written == request.items.count {
            setNotice(id, "Wrote \(written) change\(written == 1 ? "" : "s"); each was read back and matches.\(backupNote)")
        } else {
            let reason = problem.map { "\($0)" } ?? results.last?.note ?? "stopped"
            setError(id, "Writing stopped after \(written) of \(request.items.count): \(reason)\(backupNote)"
                     + (boxes == nil ? " The interface couldn't be read afterwards; read it again." : ""))
        }
    }

    // MARK: - Recall (transient)

    func recall(preset: Int) {
        guard let item = current, canAct else { return }
        do {
            try transport(for: item).send(Codec.patchSelect(preset))
            setNotice(item.id, "Recalled preset \(preset + 1) on every box of \(item.name).")
        } catch { fail(item.id, error) }
    }

    // MARK: - Backups

    /// One folder per interface (see `BackupStore`).
    func backupsFolder(for item: InterfaceItem, boxes: [BoxState]) -> URL {
        BackupStore.folder(tag: boxes.first?.tag, deviceName: item.name, deviceID: item.device?.id)
    }

    func automaticBackups() -> [URL] {
        guard let item = current else { return [] }
        return BackupStore.list(in: backupsFolder(for: item, boxes: boxes))
    }

    func revealBackups() {
        guard let item = current else { return }
        let folder = backupsFolder(for: item, boxes: boxes)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    var backupData: Data { BackupFile.encode(boxes) }
    var suggestedBackupName: String { BackupFile.suggestedName(for: boxes, deviceName: current?.name ?? "emagic") }
}
