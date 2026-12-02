import SwiftUI
import UnitorKit

/// Every write, before it happens. Writing goes straight into the boxes' memory.
struct ReviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: AppModel.ReviewRequest
    @State private var confirm = false
    @State private var showBytes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title).font(.title3.weight(.semibold))
            Label("These writes go into each box's memory and are permanent. A backup of the whole interface is saved first, and every write is read back to check it.",
                  systemImage: "exclamationmark.shield")
                .font(.callout)
            List {
                ForEach(groupedBoxes, id: \.self) { box in
                    Section(boxTitle(box)) {
                        ForEach(request.items.filter { $0.box == box }) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.summary)
                                if showBytes {
                                    Text(bytesLine(item)).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 220)
            HStack {
                Toggle("Show bytes", isOn: $showBytes)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Write \(request.items.count) Change\(request.items.count == 1 ? "" : "s")…") { confirm = true }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
        .confirmationDialog("Write to \(model.current?.name ?? "the interface") now?", isPresented: $confirm) {
            Button("Write to the Box\(groupedBoxes.count == 1 ? "" : "es")") {
                model.write(request)
                dismiss()
            }
        } message: {
            Text("\(request.items.count) write\(request.items.count == 1 ? "" : "s") to \(groupedBoxes.map(boxTitle).joined(separator: ", ")). The interface's MIDI keeps running but may pause briefly.")
        }
    }

    private var groupedBoxes: [Int] { Array(Set(request.items.map(\.box))).sorted() }

    private func boxTitle(_ box: Int) -> String {
        let model = model.boxes.first { $0.box == box }?.model.rawValue ?? "box"
        return "Box \(box + 1) (\(model))"
    }

    private func bytesLine(_ item: WriteItem) -> String {
        switch item.target {
        case .patch(_, _, let before, let after): return "\(hex(before)) → \(hex(after))   sends \(hex(item.message))"
        case .setup(_, _, _, let before, let after): return "\(hex(before)) → \(hex(after))   sends \(hex(item.message))"
        }
    }
}
