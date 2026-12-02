// Box ID tags: planning, the guard's one exception, writing and verifying, against a simulated interface.

import Foundation
import Testing
@testable import UnitorKit

@Suite struct TaggingTests {
    func box(_ model: Model, _ firmware: String, tag: String? = nil) throws -> (SimulatedInterface, BoxState) {
        let sim = SimulatedInterface(boxes: [.init(model: model, firmware: firmware, tag: tag)])
        return (sim, try Reader.readDevice(sim, timing: .fast)[0])
    }

    @Test func theMessageMatchesTheHardwareLog() throws {
        // The write that tagged the MT4 on 2026-09-26 (research/backups/hardware-logs/mt4-idtag-write-…).
        let (_, mt4) = try box(.mt4, "1.07")
        let plan = try Tagging.plan(mt4, tag: "MF260CF9")
        #expect(hex(plan.message) == "F0 00 20 31 64 13 00 00 04 60 07 04 0D 04 06 03 02 03 06 03 00 04 03 04 06 03 09 F7")
        let (_, amt8) = try box(.amt8, "2.04")
        #expect(try Tagging.plan(amt8, tag: "MF06E88B").message.prefix(11) == [0xF0, 0x00, 0x20, 0x31, 0x64, 0x13, 0x00, 0x00, 0x01, 0x30, 0x07])
    }

    @Test func writesAFirstTagAndChangesNothingElse() throws {
        for (model, fw) in [(Model.amt8, "2.04"), (.unitor8, "2.04"), (.mt4, "1.07")] {
            let (sim, before) = try box(model, fw)
            #expect(before.tag == nil)
            let plan = try Tagging.plan(before, tag: "MFABC123")
            try Tagging.write(plan, via: sim, settle: 0)
            let after = try Reader.readDevice(sim, timing: .fast)[0]
            #expect(after.tag == "MFABC123")
            #expect(Tagging.verify(plan, before: [before], after: [after]).isEmpty)
        }
    }

    @Test func refusesWhatItShouldnt() throws {
        let (_, tagged) = try box(.amt8, "2.04", tag: "MF06E88B")
        #expect(throws: UnitorError.self) { try Tagging.plan(tagged, tag: "MFABC123") }          // never overwrite

        let (_, old) = try box(.unitor8, "1.29")
        #expect(throws: UnitorError.self) { try Tagging.plan(old, tag: "MFABC123") }             // not verified

        let (_, ok) = try box(.amt8, "2.04")
        for bad in ["MF12345", "MF1234567", "mf123456", "MFabc123", "XX123456", "MF12345G"] {
            #expect(throws: UnitorError.self) { try Tagging.plan(ok, tag: bad) }
        }

        let sim = SimulatedInterface(boxes: [.init(model: .amt8, firmware: "2.04")])
        sim.unansweredPatches = [[0, 5]]
        let partial = try Reader.readDevice(sim, timing: .fast)[0]
        #expect(throws: UnitorError.self) { try Tagging.plan(partial, tag: "MFABC123") }         // can't back up

        let junk = SimulatedInterface(boxes: [.init(model: .amt8, firmware: "2.04")])
        junk.boxes[0].memory[0x01]![0x33] = 0x01                                                  // not empty, not a tag
        let dirty = try Reader.readDevice(junk, timing: .fast)[0]
        #expect(dirty.tag == nil)
        #expect(throws: UnitorError.self) { try Tagging.plan(dirty, tag: "MFABC123") }
    }

    @Test func theGuardOnlyLetsThePermittedMessageThrough() throws {
        let (sim, amt8) = try box(.amt8, "2.04")
        let plan = try Tagging.plan(amt8, tag: "MFABC123")
        // Without the permit, the tag write is refused like any write to the tag bytes.
        #expect(throws: UnitorError.self) { try Guard.check(plan.message) }
        #expect(throws: UnitorError.self) { try sim.send(plan.message) }
        // The permit covers exactly one message: not another tag, and not another box.
        let other = try Tagging.plan(amt8, tag: "MFABC124").message
        #expect(throws: UnitorError.self) { try Guard.check(other, permit: plan.permit) }
        #expect(throws: UnitorError.self) { try sim.send(other, permit: plan.permit) }
        var otherBox = plan.message; otherBox[7] = 0x08
        #expect(throws: UnitorError.self) { try Guard.check(otherBox, permit: plan.permit) }
        // Ordinary messages are still checked normally when a permit is passed along.
        #expect(throws: UnitorError.self) { try Guard.check([0xF0, 0x00, 0x20, 0x31, 0x64, 0x0F, 0x00, 0x00, 0xF7], permit: plan.permit) }
        try Guard.check(try Codec.versionRequest(), permit: plan.permit)
        #expect(sim.boxes[0].memory[0x01]![0x30] == 0)                                             // nothing was written
    }

    @Test func verifyNoticesOtherChanges() throws {
        let (sim, before) = try box(.amt8, "2.04")
        let plan = try Tagging.plan(before, tag: "MFABC123")
        try Tagging.write(plan, via: sim, settle: 0)
        sim.externallySet(box: 0, patch: 4, routing: [1, 1, 1, 1, 1, 1, 1, 1])
        sim.boxes[0].memory[0x01]![0x20] = 0x05
        let problems = Tagging.verify(plan, before: [before], after: try Reader.readDevice(sim, timing: .fast))
        #expect(problems.contains("box 1 preset 5 changed"))
        #expect(problems.contains("box 1 section 01 byte 20 changed"))
        #expect(problems.count == 2)
    }

    @Test func tagsABoxOnAChainAndChecksItsNeighbours() throws {
        let sim = SimulatedInterface(boxes: [.init(model: .amt8, firmware: "2.04", tag: "MF06E88B"), .init(model: .unitor8, firmware: "2.04")])
        let before = try Reader.readDevice(sim, timing: .fast)
        let plan = try Tagging.plan(before[1], tag: "MFABC123")
        #expect(plan.box == 1 && plan.message[7] == 0x08)
        try Tagging.write(plan, via: sim, settle: 0)
        let after = try Reader.readDevice(sim, timing: .fast)
        #expect(after.map(\.tag) == ["MF06E88B", "MFABC123"])
        #expect(Tagging.verify(plan, before: before, after: after).isEmpty)
        // A change on the neighbour, or a box that stops answering, is a failure.
        sim.boxes[0].memory[0x01]![0x02] = 0x00
        #expect(Tagging.verify(plan, before: before, after: try Reader.readDevice(sim, timing: .fast)) == ["box 1 section 01 byte 02 changed"])
        #expect(Tagging.verify(plan, before: before, after: [after[0]]).contains("box 2 didn't answer afterwards"))
    }

    @Test func writeRechecksTheTagBytesFirst() throws {
        let (sim, before) = try box(.mt4, "1.07")
        let plan = try Tagging.plan(before, tag: "MFABC123")
        sim.boxes[0].memory[0x04]![0x20] = 0x4D                         // something appeared at 0x60 since the read
        let sent = sim.received.count
        #expect(throws: UnitorError.self) { try Tagging.write(plan, via: sim, settle: 0) }
        #expect(!sim.received.dropFirst(sent).contains { $0[5] == Emagic.setupWrite })
    }

    @Test func theConfirmationCodeFollowsTheBoxAndItsContents() throws {
        let sim = SimulatedInterface(boxes: [.init(model: .amt8, firmware: "2.04")])
        let a = try Reader.readDevice(sim, timing: .fast)
        let code = Tagging.confirmationCode(deviceID: 42, usbLocation: 0x0833_4000, boxes: a, box: 0, tag: "MFABC123")
        #expect(code.count == 8)
        #expect(code == Tagging.confirmationCode(deviceID: 42, usbLocation: 0x0833_4000, boxes: try Reader.readDevice(sim, timing: .fast), box: 0, tag: "MFABC123"))
        #expect(code != Tagging.confirmationCode(deviceID: 43, usbLocation: 0x0833_4000, boxes: a, box: 0, tag: "MFABC123"))
        #expect(code != Tagging.confirmationCode(deviceID: 42, usbLocation: 0x0831_0000, boxes: a, box: 0, tag: "MFABC123"))
        #expect(code != Tagging.confirmationCode(deviceID: 42, usbLocation: 0x0833_4000, boxes: a, box: 0, tag: "MFABC124"))
        sim.externallySet(box: 0, patch: 31, routing: [0, 0, 0, 0, 0, 0, 0, 1])
        #expect(code != Tagging.confirmationCode(deviceID: 42, usbLocation: 0x0833_4000, boxes: try Reader.readDevice(sim, timing: .fast), box: 0, tag: "MFABC123"))
    }

    @Test func aBackupFromJustBeforeTaggingRestoresToTheTaggedBox() throws {
        let (sim, before) = try box(.amt8, "2.04")
        try Tagging.write(try Tagging.plan(before, tag: "MFABC123"), via: sim, settle: 0)
        sim.externallySet(box: 0, patch: 3, routing: [0, 0, 0, 0, 0, 0, 0, 0])
        let now = try Reader.readDevice(sim, timing: .fast)
        // Untagged backup, tagged box: refused, unless the ledger says this box got exactly this tag after it.
        #expect(throws: UnitorError.self) { try Planner.planRestore([before], against: now) }
        #expect(throws: UnitorError.self) { try Planner.planRestore([before], against: now, taggedSince: [0: "MFOTHER1"]) }
        let items = try Planner.planRestore([before], against: now, taggedSince: [0: "MFABC123"])
        #expect(items.count == 1)
    }

    @Test func theLedgerRecordsAndAnswers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unitor-ledger-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("tags.jsonl")
        let backup = dir.appendingPathComponent("MT4 1a2b/MT4 2026-12-02 101010.syx")
        let e = TagLedger.Entry(event: .attempt, tag: "MFABC123", model: "MT4", firmware: "1.07", interface: "MT4",
                                uniqueID: 0x1A2B, usbLocation: 0x0833_4000, ports: ["MT4 Port 1"], box: 0, backup: backup.path)
        try TagLedger.append(e, to: url)
        var done = e; done.event = .verified
        try TagLedger.append(done, to: url)
        #expect(TagLedger.entries(at: url).map(\.event) == [.attempt, .verified])
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("MF06E88B"), withIntermediateDirectories: true)
        #expect(TagLedger.knownTags(at: url, backups: dir) == ["MFABC123", "MF06E88B"])
        #expect(TagLedger.tagsWritten(after: backup, at: url) == [0: "MFABC123"])
        #expect(TagLedger.tagsWritten(after: dir.appendingPathComponent("other.syx"), at: url).isEmpty)
    }

    @Test func backupsGoToOneFolderPerInterfaceAndNeverOverwrite() throws {
        #expect(BackupStore.folder(tag: "MF06E88B", deviceName: "Unitor Left", deviceID: 5).lastPathComponent == "MF06E88B")
        #expect(BackupStore.folder(tag: nil, deviceName: "MT4", deviceID: -1).lastPathComponent == "MT4 ffffffff")
        #expect(BackupStore.folder(tag: nil, deviceName: "a/b:c", deviceID: nil).lastPathComponent == "a-b-c demo")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("unitor-backups-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let boxes = try Reader.readDevice(SimulatedInterface.demo(), timing: .fast)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try BackupStore.save(boxes, in: dir, deviceName: "Demo", date: when)
        #expect(try BackupFile.decode(Data(contentsOf: url)).count == boxes.count)
        #expect(throws: (any Error).self) { try BackupStore.save(boxes, in: dir, deviceName: "Demo", date: when) }
        #expect(BackupStore.list(in: dir).map(\.lastPathComponent) == [url.lastPathComponent])
    }

    @Test func aLostTagSectionIsNotUntagged() throws {
        let sim = SimulatedInterface(boxes: [.init(model: .amt8, firmware: "2.04", tag: "MF06E88B")])
        sim.unansweredSections = [[0, 1]]
        let b = try Reader.readDevice(sim, timing: .fast, tagsOnly: true)[0]
        #expect(b.tag == nil && b.sections[b.model.tagLocation.section] == nil)   // unknown, not "untagged"
        let full = try Reader.readDevice(sim, timing: .fast)[0]
        #expect(throws: UnitorError.self) { try Tagging.plan(full, tag: "MFABC123") }
    }

    @Test func randomTagsAreValidAndNew() {
        let taken: Set<String> = ["MF000000", "MF06E88B"]
        for _ in 0..<200 {
            let t = Tagging.random(avoiding: taken)
            #expect(Tagging.isValid(t) && !taken.contains(t))
        }
    }

    @Test func aTagsOnlyReadIsQuickAndFindsTheTag() throws {
        let sim = SimulatedInterface(boxes: [.init(model: .amt8, firmware: "2.04", tag: "MF06E88B"), .init(model: .unitor8, firmware: "2.04")])
        let boxes = try Reader.readDevice(sim, timing: .fast, tagsOnly: true)
        #expect(boxes.map(\.tag) == ["MF06E88B", nil])
        #expect(!sim.received.contains { $0[5] == Emagic.patchRequest })
        #expect(boxes.allSatisfy { !$0.isComplete })       // never good enough for a backup
    }
}
