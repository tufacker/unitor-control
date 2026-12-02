import SwiftUI
import UnitorKit

/// The 32 routing presets: pick one, then click matrix cells to route an input to an output.
struct PatchesView: View {
    @Environment(AppModel.self) private var model
    let box: BoxState
    let portNames: [String]
    @State private var confirmRecall = false

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                presetStrip
                HStack(alignment: .top, spacing: 24) {
                    matrix
                    sideActions
                }
            }
            .padding(18)
        }
        .confirmationDialog("Recall preset \(model.selectedPreset + 1) now?", isPresented: $confirmRecall) {
            Button("Recall Preset \(model.selectedPreset + 1)") { model.recall(preset: model.selectedPreset) }
        } message: {
            Text("Every box on this interface switches to preset \(model.selectedPreset + 1) straight away. Nothing is stored.")
        }
    }

    private var presetStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Patch Mode presets").font(.headline)
            let columns = Array(repeating: GridItem(.fixed(38), spacing: 6), count: 16)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                ForEach(0..<Emagic.patchCount, id: \.self) { n in presetButton(n) }
            }
            Text("● active preset · ◇ factory routing · orange = edited, not yet written. Presets with the same routing as the selected one are tinted.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func presetButton(_ n: Int) -> some View {
        let selected = model.selectedPreset == n
        let r = model.routing(box: box.box, patch: n)
        let sameAsSelected = !selected && r != nil && r == model.routing(box: box.box, patch: model.selectedPreset)
        let factory = r.map { Array($0.prefix(box.model.outputs)) == Array(Emagic.factoryPatch.prefix(box.model.outputs)) } ?? false
        return Button { model.selectedPreset = n } label: {
            VStack(spacing: 1) {
                Text("\(n + 1)").font(.body.monospacedDigit().weight(selected ? .bold : .regular))
                Text((box.activePreset == n + 1 ? "●" : "") + (factory ? "◇" : "")).font(.system(size: 8)).frame(height: 9)
            }
            .frame(width: 38, height: 34)
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.25) : sameAsSelected ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(model.isEdited(box: box.box, patch: n) ? Color.orange : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .help("Preset \(n + 1)")
    }

    private var matrix: some View {
        let routing = model.routing(box: box.box, patch: model.selectedPreset) ?? Array(repeating: 0, count: 8)
        let original = box.patches[model.selectedPreset] ?? routing
        let ins = box.model.inputs, outs = box.model.outputs
        return VStack(alignment: .leading, spacing: 8) {
            Text("Preset \(model.selectedPreset + 1): which inputs reach each output").font(.headline)
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Text("")
                    ForEach(1...ins, id: \.self) { i in
                        Text("In \(i)").font(.caption.weight(.medium)).frame(width: 44)
                            .help(label(i))
                    }
                }
                ForEach(1...outs, id: \.self) { o in
                    GridRow {
                        Text("Out \(o)" + (label(o).isEmpty ? "" : " · \(label(o))"))
                            .font(.callout).lineLimit(1).frame(width: 170, alignment: .trailing)
                        ForEach(1...ins, id: \.self) { i in
                            cell(on: Routing.isRouted(routing, input: i, output: o),
                                 changed: Routing.isRouted(routing, input: i, output: o) != Routing.isRouted(original, input: i, output: o))
                                .onTapGesture { model.toggleRoute(input: i, output: o) }
                                .help("In \(i) → Out \(o)")
                        }
                    }
                }
            }
            if box.model == .mt4 { Text("The MT4 has 2 inputs and 4 outputs.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func cell(on: Bool, changed: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(on ? Color.accentColor : Color.secondary.opacity(0.12))
            .frame(width: 44, height: 30)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(changed ? Color.orange : .clear, lineWidth: 2.5))
            .overlay(on ? Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) : nil)
            .contentShape(Rectangle())
    }

    private var sideActions: some View {
        let n = model.selectedPreset
        let current = model.routing(box: box.box, patch: n) ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text("Preset \(n + 1)").font(.headline)
            Button("Copy Routing") { model.clipboard = current }
            Button("Paste Routing") { if let c = model.clipboard { model.setRouting(c, box: box.box, patch: n) } }
                .disabled(model.clipboard == nil)
            Button("Factory Routing") { model.setRouting(Array(Emagic.factoryPatch), box: box.box, patch: n) }
            Button("Clear All Routes") { model.setRouting(Array(repeating: 0, count: 8), box: box.box, patch: n) }
            Button("Undo Edits to This Preset") { model.setRouting(box.patches[n] ?? current, box: box.box, patch: n) }
                .disabled(!model.isEdited(box: box.box, patch: n))
            Divider().padding(.vertical, 4)
            Button("Recall Preset \(n + 1)…") { confirmRecall = true }
                .disabled(!model.canAct)
            Text("Switches the boxes to this stored preset now. Recall uses what's in the box, so write your edits first.")
                .font(.caption).foregroundStyle(.secondary).frame(width: 200, alignment: .leading)
        }
        .frame(width: 210, alignment: .leading)
    }

    private func label(_ jack: Int) -> String {
        guard portNames.indices.contains(jack - 1) else { return "" }
        let name = portNames[jack - 1]
        return name.hasSuffix("Port \(jack)") ? "" : name
    }
}
