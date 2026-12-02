// Reading, planning, writing, verifying and restoring, against a simulated interface.

import Foundation
import Testing
@testable import UnitorKit

@Suite struct ReadWriteTests {
    @Test func readsAChainAndStopsAfterAnMT4() throws {
        let rig = SimulatedInterface.demo()
        let boxes = try Reader.readDevice(rig, timing: .fast)
        #expect(boxes.map(\.model) == [.amt8, .unitor8])
        #expect(boxes[0].patches.count == 32 && boxes[0].sections.keys.sorted() == [0, 1, 2])
        #expect(boxes[1].sections.keys.sorted() == [0, 1, 2, 3])
        #expect(boxes[0].tag == "MF1A2B3C" && boxes[1].tag == nil)

        let mt4 = SimulatedInterface(boxes: [.init(model: .mt4, firmware: "1.07")])
        let read = try Reader.readDevice(mt4, timing: .fast)
        #expect(read.map(\.model) == [.mt4] && read[0].sections.keys.sorted() == [4])
        // An MT4 can't have a chain behind it: no requests for box 1 were sent.
        #expect(!mt4.received.contains { $0.count > 7 && $0[7] == 0x08 })
    }

    @Test func aSilentInterfaceIsReported() {
        let rig = SimulatedInterface.demo()
        rig.silent = true
        #expect(throws: UnitorError.self) { try Reader.readDevice(rig, timing: .fast) }
        // Waking the driver is tried once; if the interface still doesn't answer, it's still reported.
        var wakes = 0
        #expect(throws: UnitorError.self) { try Reader.readDevice(rig, timing: .fast, wake: { wakes += 1 }) }
        #expect(wakes == 1)
    }

    @Test func aStuckMT4AnswersAfterTheDriverIsWoken() throws {
        // Seen on real MT4s: just after being plugged in, replies don't arrive until another emagic interface
        // has been talked to. The reader wakes the driver once, then asks again.
        let mt4 = SimulatedInterface(boxes: [.init(model: .mt4, firmware: "1.07")])
        mt4.silent = true
        var wakes = 0
        let boxes = try Reader.readDevice(mt4, timing: .fast, wake: { wakes += 1; mt4.silent = false })
        #expect(wakes == 1 && boxes.map(\.model) == [.mt4] && boxes[0].patches.count == 32)
        // An interface that answers straight away never triggers a wake.
        let awake = SimulatedInterface(boxes: [.init(model: .mt4, firmware: "1.07")])
        _ = try Reader.readDevice(awake, timing: .fast, wake: { wakes += 1 })
        #expect(wakes == 1)
    }

    @Test func plansOnlyRealChanges() throws {
        let rig = SimulatedInterface.demo()
        let boxes = try Reader.readDevice(rig, timing: .fast)
        var draft = Draft()
        let current = boxes[0].patches[0]!
        draft.setRouting(Routing.toggled(current, input: 1, output: 1), box: 0, patch: 0, current: current)
        draft.setRouting(current, box: 0, patch: 5, current: current)           // no change: dropped
        draft.setByte(0x26, box: 0, section: 1, offset: 0, current: 0x24)        // In 1 also blocks SysEx
        draft.setByte(0x24, box: 0, section: 1, offset: 1, current: 0x24)        // no change: dropped
        #expect(draft.count == 2)
        let items = try Planner.plan(draft, against: boxes)
        #expect(items.count == 2)
        #expect(items[0].summary.hasPrefix("Preset 1: Out 1 ← In 1"))
        #expect(items[1].summary.contains("In 1 filter: SysEx, Active Sensing, System Reset"))
    }

    @Test func refusesProtectedBytes() throws {
        let boxes = try Reader.readDevice(SimulatedInterface.demo(), timing: .fast)
        var draft = Draft()
        draft.bytes[.init(box: 0, section: 0, offset: 0x03)] = 0x47     // Global: F5 port-select bytes
        #expect(throws: UnitorError.self) { try Planner.plan(draft, against: boxes) }
        draft = Draft()
        draft.bytes[.init(box: 0, section: 1, offset: 0x30)] = 0x41     // the box ID tag
        #expect(throws: UnitorError.self) { try Planner.plan(draft, against: boxes) }
        draft = Draft()
        draft.bytes[.init(box: 0, section: 0, offset: 0x07)] = 0x01     // LED brightness is allowed
        #expect(try Planner.plan(draft, against: boxes).count == 1)
    }

    @Test func writesAndVerifies() throws {
        let rig = SimulatedInterface.demo()
        let boxes = try Reader.readDevice(rig, timing: .fast)
        var draft = Draft()
        let routing: [UInt8] = [0x80, 0, 0, 0, 0, 0, 0, 0x01]
        draft.setRouting(routing, box: 1, patch: 31, current: boxes[1].patches[31])
        draft.setByte(0x34, box: 0, section: 2, offset: 0x08, current: 0x24)   // Out 1, Patch Mode: + Realtime
        let results = try Planner.apply(try Planner.plan(draft, against: boxes), via: rig, settle: 0)
        #expect(results.count == 2 && results.allSatisfy { $0.verified })
        #expect(rig.boxes[1].patches[31] == routing)
        #expect(rig.boxes[0].memory[2]![0x08] == 0x34)
    }

    @Test func stopsWhenTheBoxChangedSinceItWasRead() throws {
        let rig = SimulatedInterface.demo()
        let boxes = try Reader.readDevice(rig, timing: .fast)
        var draft = Draft()
        draft.setRouting([0, 0, 0, 0, 0, 0, 0, 0], box: 0, patch: 3, current: boxes[0].patches[3])
        rig.externallySet(box: 0, patch: 3, routing: [1, 1, 1, 1, 1, 1, 1, 1])
        let results = try Planner.apply(try Planner.plan(draft, against: boxes), via: rig, settle: 0)
        #expect(results.count == 1 && !results[0].verified)
        #expect(rig.boxes[0].patches[3] == [1, 1, 1, 1, 1, 1, 1, 1])              // nothing written
        #expect(!rig.received.contains { $0.count > 5 && $0[5] == Emagic.patchWrite })
    }

    @Test func stopsAtAFailedReadBack() throws {
        let rig = SimulatedInterface.demo()
        let boxes = try Reader.readDevice(rig, timing: .fast)
        rig.corruptWrites = [[0, 4]]
        var draft = Draft()
        draft.setRouting([1, 0, 0, 0, 0, 0, 0, 0], box: 0, patch: 4, current: boxes[0].patches[4])
        draft.setRouting([2, 0, 0, 0, 0, 0, 0, 0], box: 0, patch: 5, current: boxes[0].patches[5])
        let results = try Planner.apply(try Planner.plan(draft, against: boxes), via: rig, settle: 0)
        #expect(results.count == 1 && !results[0].verified && results[0].note?.contains("Read back") == true)
        #expect(rig.boxes[0].patches[5] == Emagic.factoryPatch)                    // the next write never happened
    }

    @Test func backupRoundTripAndMinimalRestore() throws {
        let rig = SimulatedInterface.demo()
        let original = try Reader.readDevice(rig, timing: .fast)
        let file = BackupFile.encode(original)
        let decoded = try BackupFile.decode(file)
        #expect(decoded == original)

        // Change two things, then restore: exactly those two writes come back.
        var draft = Draft()
        draft.setRouting([0, 0, 0, 0, 0, 0, 0, 0], box: 0, patch: 7, current: original[0].patches[7])
        draft.setByte(0x7F, box: 1, section: 1, offset: 0x0F, current: 0x24)
        _ = try Planner.apply(try Planner.plan(draft, against: original), via: rig, settle: 0)
        let changed = try Reader.readDevice(rig, timing: .fast)
        let restore = try Planner.planRestore(decoded, against: changed)
        #expect(restore.count == 2)
        let results = try Planner.apply(restore, via: rig, settle: 0)
        #expect(results.allSatisfy { $0.verified })
        let after = try Reader.readDevice(rig, timing: .fast)
        #expect(after.map(\.patches) == original.map(\.patches))
    }

    @Test func restoreNeverTouchesProtectedBytes() throws {
        let rig = SimulatedInterface.demo()
        let current = try Reader.readDevice(rig, timing: .fast)
        var backup = current
        var g = backup[0].sections[0]!.data
        g[0x03] = 0x00; g[0x07] = 0x01                     // a port-select byte and an LED byte differ
        backup[0].sections[0] = SetupData(box: 0, section: 0, offset: 0, data: g)
        var c = backup[0].sections[1]!.data
        c[0x20] = 0x41                                     // a byte past the filters (timecode area) differs
        backup[0].sections[1] = SetupData(box: 0, section: 1, offset: 0, data: c)
        let items = try Planner.planRestore(backup, against: current)
        #expect(items.count == 1)
        if case .setup(_, let section, let offset, _, _) = items[0].target {
            #expect(section == 0 && offset == 0x07)
        } else { Issue.record("expected the LED write only") }
    }

    @Test func restoreRefusesADifferentlyTaggedBox() throws {
        let rig = SimulatedInterface.demo()
        let current = try Reader.readDevice(rig, timing: .fast)
        var backup = current
        var c = backup[0].sections[1]!.data
        c.replaceSubrange(0x30..<0x38, with: Array("MF999999".utf8))
        backup[0].sections[1] = SetupData(box: 0, section: 1, offset: 0, data: c)
        #expect(throws: UnitorError.self) { try Planner.planRestore(backup, against: current) }
    }

    @Test func incompleteReadsAreReportedAndNotPlanned() throws {
        let rig = SimulatedInterface.demo()
        rig.unansweredPatches = [[0, 5]]
        let boxes = try Reader.readDevice(rig, timing: .fast)
        #expect(!boxes[0].isComplete && boxes[0].missing != nil && boxes[1].isComplete)
        var draft = Draft()
        draft.setRouting(Array(repeating: 0, count: 8), box: 0, patch: 5, current: nil)
        #expect(throws: UnitorError.self) { try Planner.plan(draft, against: boxes) }
    }

    @Test func mt4PlanRefusesInvisibleBits() throws {
        let rig = SimulatedInterface(boxes: [.init(model: .mt4, firmware: "1.10")])
        let boxes = try Reader.readDevice(rig, timing: .fast)
        let cur = boxes[0].patches[0]!
        var draft = Draft()
        var r = cur; r[6] ^= 0x01                           // output 7 doesn't exist on an MT4
        draft.setRouting(r, box: 0, patch: 0, current: cur)
        #expect(throws: UnitorError.self) { try Planner.plan(draft, against: boxes) }
        draft = Draft()
        r = Routing.masked(Routing.toggled(cur, input: 2, output: 4), current: cur, model: .mt4)
        draft.setRouting(r, box: 0, patch: 0, current: cur)
        #expect(try Planner.plan(draft, against: boxes).count == 1)
    }

    @Test func restoreRefusesTheWrongModel() throws {
        let amt = try Reader.readDevice(SimulatedInterface(boxes: [.init(model: .amt8, firmware: "2.04")]), timing: .fast)
        let u8 = try Reader.readDevice(SimulatedInterface(boxes: [.init(model: .unitor8, firmware: "1.29")]), timing: .fast)
        #expect(throws: UnitorError.self) { try Planner.planRestore(amt, against: u8) }
    }

    @Test func neverSendsAForbiddenCommand() throws {
        let rig = SimulatedInterface.demo()
        let boxes = try Reader.readDevice(rig, timing: .fast)
        var draft = Draft()
        for n in 0..<32 { draft.setRouting([UInt8(n), 0, 0, 0, 0, 0, 0, 0], box: 0, patch: n, current: boxes[0].patches[n]) }
        _ = try Planner.apply(try Planner.plan(draft, against: boxes), via: rig, settle: 0)
        #expect(!rig.received.contains { Emagic.forbiddenCommands.contains($0[5]) })
    }
}
