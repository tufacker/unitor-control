import SwiftUI
import UniformTypeIdentifiers
import UnitorKit

struct SyxDocument: FileDocument {
    static var readableContentTypes: [UTType] { [UTType(filenameExtension: "syx") ?? .data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Save the interface's settings to a .syx file, and put a saved file back.
struct BackupsView: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false
    @State private var importing = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Button("Save Backup…") { exporting = true }
                    Button("Restore From File…") { importing = true }.disabled(!model.canAct)
                    Spacer()
                    Button("Show Automatic Backups in Finder") { model.revealBackups() }
                }
            } footer: {
                Text("A backup is every reply the boxes gave when read (presets and setup), as a standard .syx file. Restoring needs a backup of the same box (model and ID tag) and writes only what differs in the presets, filters and LED levels, after you review it.")
            }
            Section("Taken automatically before each write") {
                let files = model.automaticBackups()
                if files.isEmpty {
                    Text("None yet.").foregroundStyle(.secondary)
                }
                ForEach(files, id: \.self) { url in
                    HStack {
                        Text(url.deletingPathExtension().lastPathComponent)
                        Spacer()
                        Button("Restore…") { model.reviewRestore(from: url) }.disabled(!model.canAct)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .fileExporter(isPresented: $exporting, document: SyxDocument(data: model.backupData),
                      contentType: UTType(filenameExtension: "syx") ?? .data,
                      defaultFilename: model.suggestedBackupName) { _ in }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "syx") ?? .data]) { result in
            if case .success(let url) = result {
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                model.reviewRestore(from: url)
            }
        }
    }
}
