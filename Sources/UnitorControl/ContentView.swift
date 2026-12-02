import SwiftUI
import UnitorKit

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: Binding(get: { model.selection }, set: { model.select($0) })) {
                Section("Interfaces") {
                    ForEach(model.interfaces.filter { !$0.isDemo }) { item in
                        InterfaceRow(item: item, state: model.states[item.id])
                    }
                    if model.interfaces.allSatisfy(\.isDemo) {
                        Text("No emagic interface found. Connect one by USB; Apple's emagic driver is built into macOS.")
                            .font(.callout).foregroundStyle(.secondary)
                            .lineLimit(5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Section("Try it without hardware") {
                    ForEach(model.interfaces.filter(\.isDemo)) { item in
                        InterfaceRow(item: item, state: model.states[item.id])
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250)
        } detail: {
            if let item = model.current {
                InterfaceView(item: item)
            } else {
                ContentUnavailableView("Choose an interface", systemImage: "cable.connector",
                                       description: Text("Unitor8, Unitor8 MkII, AMT8 and MT4 are supported."))
            }
        }
        .sheet(item: $model.review) { request in ReviewSheet(request: request) }
    }
}

struct InterfaceRow: View {
    let item: InterfaceItem
    let state: InterfaceState?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(item.name).fontWeight(.medium)
                if item.offline { Text("offline").font(.caption).foregroundStyle(.secondary) }
            }
            if let boxes = state?.boxes, !boxes.isEmpty {
                Text(boxes.map { "\($0.model.rawValue) \($0.version.firmware)" }.joined(separator: " + "))
                    .font(.caption).foregroundStyle(.secondary)
            } else if state?.error != nil {
                Text("not answering").font(.caption).foregroundStyle(.orange)
            }
        }
        .tag(item.id)
        .padding(.vertical, 2)
    }
}

struct InterfaceView: View {
    @Environment(AppModel.self) private var model
    let item: InterfaceItem
    @State private var tab = Tab.patches

    enum Tab: String, CaseIterable { case patches = "Patches", filters = "Filters", setup = "Setup", backups = "Backups" }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            Divider()
            if let notice = model.state.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.green.opacity(0.08))
                Divider()
            }
            if let error = model.state.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.08))
                Divider()
            }
            if let box = model.box {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420).padding(.top, 12)
                Group {
                    switch tab {
                    case .patches: PatchesView(box: box, portNames: box.box == 0 ? item.portNames : [])
                    case .filters: FiltersView(box: box, portNames: box.box == 0 ? item.portNames : [])
                    case .setup: SetupView(box: box)
                    case .backups: BackupsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .disabled(model.busy != nil && tab != .backups)
            } else if model.busy == nil {
                ContentUnavailableView {
                    Label("Nothing read yet", systemImage: "arrow.clockwise")
                } description: {
                    Text(item.offline ? "Core MIDI lists this interface as offline." : "Read the interface to see its presets and settings.")
                } actions: {
                    Button("Read") { model.refresh() }.disabled(item.offline)
                }
            } else {
                Spacer()
            }
            if !model.state.draft.isEmpty { applyBar }
        }
    }

    private var header: some View {
        @Bindable var model = model
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.title2.weight(.semibold))
                if let readAt = model.state.readAt {
                    Text("Read \(readAt.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.boxes.count > 1 {
                Picker("Box", selection: $model.selectedBox) {
                    ForEach(model.boxes) { b in Text("Box \(b.box + 1): \(b.model.rawValue)").tag(b.box) }
                }
                .frame(maxWidth: 220)
            }
            if let b = model.box {
                Text("\(b.model.rawValue) · firmware \(b.version.firmware)" + (b.tag.map { " · \($0)" } ?? ""))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).font(.callout).foregroundStyle(.secondary)
            }
            Button { model.refresh() } label: { Label("Read Again", systemImage: "arrow.clockwise") }
                .disabled(!model.canAct || item.offline)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var applyBar: some View {
        HStack {
            Image(systemName: "pencil.circle.fill").foregroundStyle(.orange)
            Text("\(model.state.draft.count) unsent change\(model.state.draft.count == 1 ? "" : "s"). Nothing reaches the box until you review and write.")
            Spacer()
            Button("Discard", role: .destructive) { model.discardEdits() }
                .disabled(model.busy != nil)
            Button("Review…") { model.reviewDraft() }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canAct)
        }
        .padding(12)
        .background(.orange.opacity(0.10))
    }
}
