import AppKit
import SwiftUI

/// Asks where to put the exported files, and writes them. The toolbar and the File menu share it.
@MainActor
@Observable
final class Exporter {
    static let shared = Exporter()

    var saved: URL?
    var problem: String?

    func export(_ model: LoopModel, as title: String, for device: EQDevice?) {
        Task {
            guard let export = await model.export(as: title, for: device) else { return }
            let panel = NSSavePanel()
            panel.title = "Export EQ"
            panel.message = "MuseEQ makes a folder with the settings and a page that explains them."
            panel.showsTagField = false
            panel.nameFieldLabel = "Folder:"
            panel.nameFieldStringValue = export.folderName
            panel.prompt = "Export"
            let answer = if let window = NSApp.mainWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
            guard answer == .OK, let folder = panel.url else { return }
            do {
                try export.write(to: folder)
                saved = folder
            } catch { problem = error.localizedDescription }
        }
    }
}

/// What the EQ can be exported for.
struct ExportChoices: View {
    let model: LoopModel
    let title: String

    var body: some View {
        ForEach(EQDevice.all) { device in Button("For \(device.name)…") { Exporter.shared.export(model, as: title, for: device) } }
        Divider()
        Button("For Other EQ Apps…") { Exporter.shared.export(model, as: title, for: nil) }
    }
}

struct ExportButton: View {
    let model: LoopModel
    let title: String
    @State private var exporter = Exporter.shared

    var body: some View {
        Menu { ExportChoices(model: model, title: title) } label: {
            Label("Export", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon)
        }
        .disabled(!model.canExport)
        .help(model.canExport ? "Save the full EQ for a device or another app" : "The EQ is flat, so there is nothing to export")
        .alert("Your EQ was exported", isPresented: Binding(get: { exporter.saved != nil }, set: { if !$0 { exporter.saved = nil } }), presenting: exporter.saved) { folder in
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            Button("Done", role: .cancel) {}
        } message: { folder in
            Text("The files are in “\(folder.lastPathComponent)”. The Settings page there says how to load them.")
        }
        .alert("The EQ could not be exported", isPresented: Binding(get: { exporter.problem != nil }, set: { if !$0 { exporter.problem = nil } })) {
        } message: {
            Text(exporter.problem ?? "")
        }
    }
}
