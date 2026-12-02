import SwiftUI
import UnitorKit

/// Box-wide settings: what's decoded is shown; only the LED brightness can be changed here.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    let box: BoxState

    var body: some View {
        Form {
            Section("Box") {
                LabeledContent("Model", value: box.model.rawValue)
                LabeledContent("Firmware", value: box.version.firmware)
                LabeledContent("Position", value: box.box == 0 ? "On USB" : "Box \(box.box + 1) on the RS-422 chain")
                LabeledContent("ID tag", value: box.tag ?? (box.sections[box.model.tagLocation.section] == nil ? "not read" : "untagged (see docs/TAGGING.md)"))
                    .help("An optional 8-character tag stored in unused memory so tools can recognise this box on any USB port. Unitor Control shows it and never overwrites it.")
            }
            Section("Patch Mode") {
                if let p = box.activePreset { LabeledContent("Active preset", value: "\(p)") }
                if let pc = box.programChangeSelect {
                    LabeledContent("Patch Change (preset select by Program Change)",
                                   value: pc.isFactory ? "factory setting (FF)" : pc.enabled ? "In \(pc.input), channel \(pc.channel)" : "off")
                }
            }
            if box.model != .mt4, box.sections[0x00] != nil {
                Section {
                    ledStepper("I/O LEDs", offset: 0x07)
                    ledStepper("RS-422 / USB LEDs", offset: 0x08)
                } header: { Text("LED brightness") } footer: {
                    Text("The only Global setting Unitor Control changes. The rest of Global holds values the box needs (emagic's own \"initialise Global\" broke boxes), so it's never written.")
                }
            }
            if box.model == .unitor8, let s = box.sections[0x01] {
                Section("Timecode (read only)") {
                    LabeledContent("SMPTE mode", value: smpteMode(s[absolute: 0x12] ?? 0))
                    LabeledContent("Frame rate", value: frameRate(s[absolute: 0x13] ?? 0))
                }
            }
            Section {
                Text("Timecode, click input and the MT4's other global settings are decoded in the protocol notes but can't be edited yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func ledStepper(_ title: String, offset: Int) -> some View {
        let raw = model.byte(section: 0x00, offset: offset) ?? 0
        let level = LEDLevel.decode(raw)
        return LabeledContent(title) {
            if let level {
                Stepper(value: Binding(get: { level }, set: { n in
                    model.setByte(n == 0 ? 0 : UInt8(1 << (n - 1)), section: 0x00, offset: offset)
                }), in: 0...7) {
                    Text(level == 0 ? "off" : "\(level)").monospacedDigit()
                        .foregroundStyle(model.isEdited(section: 0x00, offset: offset) ? .orange : .primary)
                }
            } else {
                Text(String(format: "unrecognised value %02X (not editable)", raw)).foregroundStyle(.secondary)
            }
        }
    }

    private func smpteMode(_ b: UInt8) -> String {
        guard b & 0x01 != 0 else { return "off" }
        var s: String
        switch b & 0x11 {
        case 0x11: s = "VITC"
        default: s = b & 0x04 != 0 ? "LTC (EBU)" : "LTC (SMPTE)"
        }
        if b & 0x20 != 0 { s += ", refresh" }
        if b & 0x08 != 0 { s += ", video thru" }
        return s
    }

    private func frameRate(_ b: UInt8) -> String {
        ["24", "25", "29.97 drop", "30 non-drop", "?", "?", "30 drop", "29.97 non-drop"][Int(b & 0x07)]
    }
}
