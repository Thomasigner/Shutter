import SwiftUI
import UniformTypeIdentifiers

struct ExportSheet: View {
    let editor: EditorModel
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSettings()
    @State private var addToLibrary = true
    @State private var finished: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Export Video")
                    .font(.title2.weight(.semibold))
                Text("Creates a new file. The original clip stays untouched.")
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 8)

            Form {
                Picker("Resolution", selection: $settings.resolution) {
                    ForEach(ExportResolution.allCases) { res in
                        let size = CompositionBuilder.outputSize(project: editor.project, sourceSize: editor.sourceSize, resolution: res)
                        Text("\(res.label) — \(Format.resolution(width: Int(size.width), height: Int(size.height)))").tag(res)
                    }
                }
                Picker("Format", selection: $settings.codec) {
                    ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Add the export to the library", isOn: $addToLibrary)
                LabeledContent("Length", value: Format.preciseDuration(editor.project.outputDuration))
                LabeledContent("Edits") {
                    Text(summary).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .disabled(editor.exportProgress != nil)

            if let progress = editor.exportProgress {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress)
                    Text("Exporting… \(Int(progress * 100))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 24)
            }
            if let error = editor.exportError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 24)
            }
            if let finished {
                Label("Saved \(finished.lastPathComponent)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .padding(.horizontal, 24)
            }

            HStack {
                if let finished {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([finished]) }
                }
                Spacer()
                if editor.exportProgress != nil {
                    Button("Cancel Export") { editor.cancelExport() }
                } else if finished != nil {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Export…", action: chooseDestination)
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
        }
        .frame(width: 480)
        .onAppear { settings = model.settings.app.export }
    }

    private var summary: String {
        var parts: [String] = []
        if editor.project.hasTimingChanges { parts.append("\(editor.project.segments.count) \(editor.project.segments.count == 1 ? "section" : "sections")") }
        if !editor.project.crop.isFull { parts.append("cropped") }
        if !editor.project.texts.isEmpty { parts.append("\(editor.project.texts.count) text") }
        if editor.project.hasAudioChanges { parts.append("volume adjusted") }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
    }

    private func chooseDestination() {
        let exports = model.settings.clipsDirectory.appendingPathComponent("Exports", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        } catch {
            Log.editor.error("Couldn't create Exports folder: \(error.localizedDescription, privacy: .public)")
        }
        let panel = NSSavePanel()
        panel.directoryURL = exports
        panel.nameFieldStringValue = "\(ClipLibrary.sanitize(editor.clipName)) (Edited).mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let name = url.deletingPathExtension().lastPathComponent
        let clipID = editor.clipID
        let add = addToLibrary
        let project = editor.project
        let markers = editor.markers.compactMap { project.outputTime(forSource: $0) }
        editor.export(settings: settings, to: url) { result in
            guard case .success(let file) = result else { return }
            finished = file
            if add {
                Task {
                    do {
                        try await model.library.importFile(file, name: name, exportedFrom: clipID,
                                                           frameRate: model.store.clip(clipID)?.frameRate,
                                                           markers: markers)
                    } catch {
                        Log.editor.error("Couldn't add export to library: \(error.localizedDescription, privacy: .public)")
                        model.showHUD?(HUDMessage(kind: .error, title: "Exported, but Not Added to Library",
                                                  detail: error.localizedDescription, clipID: nil))
                    }
                }
            }
        }
    }
}
