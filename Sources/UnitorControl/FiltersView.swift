import SwiftUI
import UnitorKit

/// Per-port MIDI filters, for Computer Mode (driven from the Mac) and Patch Mode (standalone).
struct FiltersView: View {
    @Environment(AppModel.self) private var model
    let box: BoxState
    let portNames: [String]

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !box.model.hasFilters {
                    Text("The MT4 has no per-port filters.").foregroundStyle(.secondary)
                } else {
                    Picker("Mode", selection: $model.filterSection) {
                        Text("Computer Mode").tag(UInt8(0x01))
                        Text("Patch Mode (standalone)").tag(UInt8(0x02))
                    }
                    .pickerStyle(.segmented).frame(maxWidth: 380)
                    Text("Ticked = blocked on that port. Factory: Active Sensing and System Reset blocked everywhere. One switch covers MIDI Clock and Start/Stop/Continue together.")
                        .font(.caption).foregroundStyle(.secondary)
                    grid
                }
            }
            .padding(18)
        }
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("")
                ForEach(FilterClass.allCases) { c in
                    Text(c.label).font(.caption.weight(.medium)).frame(width: 82).multilineTextAlignment(.center)
                }
                Text("")
            }
            Divider().gridCellColumns(FilterClass.allCases.count + 2)
            ForEach([false, true], id: \.self) { output in
                ForEach(1...8, id: \.self) { jack in row(jack: jack, output: output) }
                if !output { Divider().gridCellColumns(FilterClass.allCases.count + 2) }
            }
        }
    }

    private func row(jack: Int, output: Bool) -> some View {
        let offset = (jack - 1) + (output ? 8 : 0)
        let section = model.filterSection
        let value = model.byte(section: section, offset: offset) ?? 0
        let original = box.sections[section]?[absolute: offset] ?? value
        let name = portNames.indices.contains(jack - 1) && !portNames[jack - 1].hasSuffix("Port \(jack)") ? " · \(portNames[jack - 1])" : ""
        return GridRow {
            Text("\(output ? "Out" : "In") \(jack)\(name)").lineLimit(1).frame(width: 160, alignment: .leading)
            ForEach(FilterClass.allCases) { c in
                let on = value & c.bit != 0
                Toggle("", isOn: Binding(get: { on }, set: { new in
                    model.setByte(new ? value | c.bit : value & ~c.bit, section: section, offset: offset)
                }))
                .labelsHidden()
                .frame(width: 82)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(((original ^ value) & c.bit) != 0 ? Color.orange : .clear, lineWidth: 2).padding(-3))
            }
            Button("Factory") { model.setByte(Emagic.factoryFilter, section: section, offset: offset) }
                .controlSize(.small)
                .disabled(value == Emagic.factoryFilter)
        }
    }
}
