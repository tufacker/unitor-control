// The codec, checked against byte sequences captured from real units (AMT8, Unitor8 MkII, MT4) in 2026.

import Testing
@testable import UnitorKit

@Suite struct ProtocolTests {
    @Test func requestsMatchHardwareProvenBytes() throws {
        #expect(try Codec.versionRequest(box: 0) == bytes(fromHex: "F0 00 20 31 64 0B 00 00 F7"))
        #expect(try Codec.patchRequest(box: 0, patch: 1) == bytes(fromHex: "F0 00 20 31 64 12 00 00 01 F7"))
        #expect(try Codec.setupRequest(box: 0, section: 1) == bytes(fromHex: "F0 00 20 31 64 14 00 00 01 00 3F F7"))
        #expect(try Codec.setupRequest(box: 0, section: 4) == bytes(fromHex: "F0 00 20 31 64 14 00 00 04 40 3F F7"))
        #expect(try Codec.scan() == bytes(fromHex: "F0 00 20 31 64 03 00 7F F7"))
        #expect(try Codec.patchRequest(box: 1, patch: 0)[7] == 0x08)
    }

    @Test func patchWriteMatchesHardwareRoundTrip() throws {
        // AMT8 patch 2 written on hardware: In 1 → Out 1 only.
        let msg = try Codec.patchWrite(box: 0, patch: 1, routing: [0x01, 0, 0, 0, 0, 0, 0, 0])
        #expect(msg == bytes(fromHex: "F0 00 20 31 64 11 00 00 01 00 00 01" + String(repeating: " 00", count: 14) + " F7"))
    }

    @Test func parsesVersions() throws {
        let mt4 = try VersionInfo.parse(bytes(fromHex: "F0 00 20 31 64 7B 00 02 31 30 37 F7"))
        #expect(mt4.model == .mt4 && mt4.firmware == "1.07" && mt4.box == 0)
        #expect(try VersionInfo.parse(bytes(fromHex: "F0 00 20 31 64 7B 00 01 32 30 34 F7")).model == .amt8)
        #expect(try VersionInfo.parse(bytes(fromHex: "F0 00 20 31 64 7B 00 00 32 30 34 F7")).model == .unitor8)
        #expect(try VersionInfo.parse(bytes(fromHex: "F0 00 20 31 64 7B 00 09 32 30 34 F7")).box == 1)
    }

    @Test func parsesFactoryPatch() throws {
        let d = try PatchData.parse(bytes(fromHex: "F0 00 20 31 64 7A 00 00 00 00 0F 0E 0F 0D 0F 0B 0F 07 0E 0F 0D 0F 0B 0F 07 0F F7"))
        #expect(d.routing == Emagic.factoryPatch)
        #expect(Routing.inputs(of: d.routing, output: 1) == [2, 3, 4, 5, 6, 7, 8])
        #expect(Routing.inputs(of: d.routing, output: 8) == [1, 2, 3, 4, 5, 6, 7])
        #expect(Routing.toggled(Routing.toggled(d.routing, input: 3, output: 5), input: 3, output: 5) == d.routing)
    }

    @Test func parsesComputerModeSetup() throws {
        let nib = String(repeating: "02 04 ", count: 16) + "00 00 00 00 00 01 00 07 00 0F 01 01" + String(repeating: " 00", count: 20)
            + " 00 03 00 05 00 08 00 01 04 08 06 0A 00 09" + String(repeating: " 00", count: 50)
        let s = try SetupData.parse(bytes(fromHex: "F0 00 20 31 64 79 00 00 01 00 3F " + nib + " F7"))
        #expect(s.section == 1 && s.offset == 0 && s.data.count == 64)
        #expect(s.data.prefix(16).allSatisfy { $0 == Emagic.factoryFilter })
        #expect(FilterClass.decode(s.data[0]) == [.activeSensing, .reset])
        #expect(s.data[0x12] == 0x01 && s.data[0x13] == 0x07)   // LTC-SMPTE at 29.97 non-drop
    }

    @Test func parsesMT4GlobalAndClickFlag() throws {
        let s = try SetupData.parse(bytes(fromHex: "F0 00 20 31 64 79 00 00 04 41 00 09 0F F7"))
        #expect(s.section == 4 && s.offset == 0x41 && s.data == [0x9F])
        #expect(try SetupData.parse(bytes(fromHex: "F0 00 20 31 64 79 00 00 43 00 00 00 01 F7")).section == 3)
    }

    @Test func guardsRefuseDangerousMessages() {
        #expect(throws: UnitorError.self) { try Codec.frame(0x7D, box: 0) }                                // firmware block
        #expect(throws: UnitorError.self) { try Codec.frame(0x05, box: 0) }                                // box renumber
        #expect(throws: UnitorError.self) { try Codec.frame(0x0C, box: 0) }                                // firmware mode
        #expect(throws: UnitorError.self) { try Codec.setupWrite(box: 0, section: 0, offset: 0x00, data: [0]) }   // Global constant
        #expect(throws: UnitorError.self) { try Codec.setupWrite(box: 0, section: 0, offset: 0x07, data: [0x10, 0x10, 0]) }
        #expect(throws: UnitorError.self) { try Codec.setupWrite(box: 0, section: 1, offset: 0x3F, data: [0, 0]) }  // past the end
        #expect(throws: UnitorError.self) { try Codec.setupWrite(box: 0, section: 4, offset: 0x00, data: [0]) }     // MT4 below 0x40
        #expect(throws: UnitorError.self) { try Codec.setupWrite(box: 0, section: 4, offset: 0x7D, data: [0]) }     // MT4 tail
        #expect(throws: UnitorError.self) { try Codec.patchRequest(box: 0, patch: 32) }
        #expect(throws: UnitorError.self) { try Codec.addr(8) }
    }

    @Test func ledWriteBytes() throws {
        #expect(try Codec.setupWrite(box: 0, section: 0, offset: 0x07, data: [0x10, 0x10])
                == bytes(fromHex: "F0 00 20 31 64 13 00 00 00 07 01 01 00 01 00 F7"))
        #expect(LEDLevel.decode(0x10) == 5 && LEDLevel.decode(0) == 0 && LEDLevel.decode(0x11) == nil)
    }

    @Test func readsBoxTags() throws {
        var data = [UInt8](repeating: 0, count: 64)
        #expect(BoxTag.read(SetupData(box: 0, section: 1, offset: 0, data: data), model: .amt8) == nil)
        data.replaceSubrange(0x30..<0x38, with: Array("MF06E88B".utf8))
        #expect(BoxTag.read(SetupData(box: 0, section: 1, offset: 0, data: data), model: .amt8) == "MF06E88B")
        data.replaceSubrange(0x30..<0x38, with: Array("MF06e88z".utf8))
        #expect(BoxTag.read(SetupData(box: 0, section: 1, offset: 0, data: data), model: .amt8) == nil)
        // The box accepts a tag write (proven on hardware), but this library refuses to build or send one.
        #expect(throws: UnitorError.self) { try Codec.setupWrite(box: 0, section: 1, offset: 0x30, data: Array("MF06E88B".utf8)) }
        let tagWrite = bytes(fromHex: "f0 00 20 31 64 13 00 00 01 30 07 04 0d 04 06 03 00 03 06 04 05 03 08 03 08 04 02 f7")
        #expect(throws: UnitorError.self) { try Guard.check(tagWrite) }
    }

    @Test func guardChecksHandBuiltMessages() throws {
        // Things a caller could assemble without the codec; every one must be stopped at the transport.
        let refused = [
            "F0 00 20 31 64 7D 00 00 01 02 03 F7",                         // firmware block
            "F0 00 20 31 64 05 00 00 01 F7",                               // renumber
            "F0 00 20 31 64 13 00 7F 01 0F 00 00 00 04 F7",                // setup write to every box
            "F0 00 20 31 64 11 00 7F 00 0F 0E 0F 0D 0F 0B 0F 07 0E 0F 0D 0F 0B 0F 07 0F F7",  // patch write to every box
            "F0 00 20 31 64 13 00 00 00 00 00 00 00 F7",                   // Global constant byte
            "F0 00 20 31 64 13 00 00 04 7D 00 00 00 F7",                   // MT4 protected tail
            "F0 00 20 31 64 13 00 00 04 60 00 00 00 F7",                   // MT4 tag
            "F0 00 20 31 64 13 00 00 01 0F 01 04 02 F7",                   // length says 2 bytes, carries 1
            "F0 00 20 31 64 13 00 00 01 0F 00 80 00 F7",                   // data byte above 7F
            "F0 00 20 31 64 0B 00 00",                                     // unterminated
            "F0 41 10 42 12 F7",                                           // not emagic
        ]
        for h in refused {
            let m = bytes(fromHex: h)
            #expect(throws: UnitorError.self, "\(h)") { try Guard.check(m) }
        }
        try Guard.check(bytes(fromHex: "F0 00 20 31 64 0B 00 00 F7"))
        try Guard.check(try Codec.setupWrite(box: 1, section: 1, offset: 0x0F, data: [0x24]))
        try Guard.check(try Codec.patchWrite(box: 0, patch: 3, routing: Array(Emagic.factoryPatch)))
    }

    @Test func inboxReassemblesPerSource() {
        let inbox = ReplyInbox()
        let a = bytes(fromHex: "F0 00 20 31 64 7B 00 00 01 02 F7")
        let b = bytes(fromHex: "F0 00 20 31 64 7B 00 08 03 04 F7")
        // Interleaved halves from two sources, with clock bytes inside the SysEx.
        inbox.receive(a[0..<5], from: 1)
        inbox.receive(b[0..<6] + [0xF8], from: 2)
        inbox.receive([0xF8] + a[5...], from: 1)
        inbox.receive(b[6...], from: 2)
        #expect(inbox.wait(timeout: 0.1) { $0 == a } == a)
        #expect(inbox.wait(timeout: 0.1) { $0 == b } == b)
        // A note-on in the middle cuts the message; nothing is delivered.
        inbox.receive(a[0..<6] + [0x90, 0x40, 0x40] + a[6...], from: 1)
        #expect(inbox.wait(timeout: 0.05) { _ in true } == nil)
    }

    @Test func mt4EditsOnlyChangeItsOwnBits() {
        let current: [UInt8] = [0xFE, 0xFD, 0xFB, 0xF7, 0xEF, 0xDF, 0xBF, 0x7F]
        let cleared = Routing.masked(Array(repeating: 0, count: 8), current: current, model: .mt4)
        #expect(cleared == [0xFC, 0xFC, 0xF8, 0xF4, 0xEF, 0xDF, 0xBF, 0x7F])
        #expect(Routing.masked([1, 2, 3, 4, 5, 6, 7, 8], current: current, model: .amt8) == [1, 2, 3, 4, 5, 6, 7, 8])
    }

    @Test func readsMT4Tag() throws {
        let reply = try SetupData.parse(bytes(fromHex:
            "F0 00 20 31 64 79 00 00 04 40 3F 00 00 09 0F" + String(repeating: " 00 00", count: 30)
            + " 04 0D 04 06 03 02 03 06 03 00 04 03 04 06 03 09" + String(repeating: " 00 00", count: 21) + " 00 03 04 07 01 00 F7"))
        #expect(reply.offset == 0x40 && reply.data[1] == 0x9F && Array(reply.data.suffix(3)) == [0x03, 0x47, 0x10])
        #expect(BoxTag.read(reply, model: .mt4) == "MF260CF9")
    }

    @Test func programChangeSelect() {
        let pc = ProgramChangeSelect(raw: 0x9F)
        #expect(pc.enabled && pc.input == 2 && pc.channel == 16)
        #expect(ProgramChangeSelect(raw: 0xFF).isFactory)
    }
}
