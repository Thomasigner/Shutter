import AppKit
import SwiftUI

struct EditorInspector: View {
    let editor: EditorModel

    var body: some View {
        Form {
            switch editor.tool {
            case .trim: TrimInspector(editor: editor)
            case .crop: CropInspector(editor: editor)
            case .text: TextInspector(editor: editor)
            }
        }
        .formStyle(.grouped)
    }
}

private struct TrimInspector: View {
    let editor: EditorModel

    var body: some View {
        Section {
            LabeledContent("Original", value: Format.preciseDuration(editor.project.sourceDuration))
            LabeledContent("After edits", value: Format.preciseDuration(editor.project.outputDuration))
        } header: {
            Text("Duration")
        }

        Section {
            Button {
                editor.setStartAtPlayhead()
            } label: {
                Label("Set Start at Playhead", systemImage: "arrow.right.to.line")
            }
            .help("Trim everything before the playhead (I)")
            Button {
                editor.setEndAtPlayhead()
            } label: {
                Label("Set End at Playhead", systemImage: "arrow.left.to.line")
            }
            .help("Trim everything after the playhead (O)")
            Button {
                editor.splitAtPlayhead()
            } label: {
                Label("Split at Playhead", systemImage: "scissors")
            }
        } header: {
            Text("Trim")
        } footer: {
            Text("Drag the yellow handles on the timeline to fine-tune. Split, then remove the parts you don't want; what's left is joined on export.")
        }

        Section("Sections") {
            ForEach(Array(editor.project.segments.enumerated()), id: \.element.id) { index, segment in
                SegmentRow(editor: editor, segment: segment, index: index)
            }
        }

        Section {
            Button("Restore Original Timing", role: .destructive) { editor.resetTiming() }
                .disabled(!editor.project.hasTimingChanges)
        }

        if !editor.audioLayout.isEmpty {
            Section("Audio") {
                if editor.stems.isEmpty {
                    VolumeRow(editor: editor, title: "Volume", stem: nil)
                } else {
                    ForEach(editor.stems, id: \.self) { stem in
                        VolumeRow(editor: editor, title: stem == .microphone ? "Microphone" : "Game Audio", stem: stem)
                    }
                }
            }
        }

        Section {
            ForEach(Array(editor.markers.enumerated()), id: \.offset) { index, time in
                MarkerRow(editor: editor, time: time, index: index)
            }
            Button {
                editor.addMarker()
            } label: {
                Label("Add Marker at Playhead", systemImage: "plus")
            }
            .help("Add a marker at the playhead (M)")
        } header: {
            Text("Markers")
        } footer: {
            Text("Press M to add a marker, [ and ] to jump between them.")
        }
    }
}

private struct VolumeRow: View {
    let editor: EditorModel
    let title: String
    let stem: AudioTrack?

    private var symbol: String {
        let muted = editor.project.volume(for: stem) == 0
        if stem == .microphone { return muted ? "mic.slash.fill" : "mic.fill" }
        return muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
    }

    var body: some View {
        let volume = editor.project.volume(for: stem)
        let muted = volume == 0
        LabeledContent(title) {
            HStack(spacing: 6) {
                Button {
                    editor.toggleMute(stem)
                } label: {
                    Image(systemName: symbol)
                        .frame(width: 18)
                        .foregroundStyle(muted ? .secondary : .primary)
                }
                .buttonStyle(.borderless)
                .help(muted ? "Unmute" : "Mute")
                Slider(value: Binding(get: { editor.project.volume(for: stem) },
                                      set: { editor.setVolume($0, for: stem) }),
                       in: 0...2)
                    .labelsHidden()
                Text("\(Int((volume * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
        }
        .contextMenu {
            Button("Reset to 100%") { editor.setVolume(1, for: stem) }
                .disabled(abs(volume - 1) < 0.001)
        }
    }
}

private struct MarkerRow: View {
    let editor: EditorModel
    let time: Double
    let index: Int

    var body: some View {
        let removed = editor.project.outputTime(forSource: time) == nil
        HStack {
            Image(systemName: "flag.fill")
                .foregroundStyle(.orange)
            Text("Marker \(index + 1)")
            Spacer()
            Text(Format.preciseDuration(time))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                editor.removeMarker(time)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.borderless)
            .help("Remove Marker")
        }
        .opacity(removed ? 0.5 : 1)
        .contentShape(.rect)
        .onTapGesture { editor.seek(toSource: time) }
        .accessibilityAction(named: "Go to Marker") { editor.seek(toSource: time) }
        .help(removed ? "This marker is in a part that's been cut" : "Go to marker")
    }
}

private struct SegmentRow: View {
    let editor: EditorModel
    let segment: TimeSegment
    let index: Int

    var body: some View {
        let selected = editor.selectedSegmentID == segment.id
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Section \(index + 1)")
                    .font(.callout.weight(selected ? .semibold : .regular))
                Text("\(Format.preciseDuration(segment.start)) – \(Format.preciseDuration(segment.end))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(String(format: "%.1fs", segment.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Menu {
                Button("Go to Start") { editor.seek(toSource: segment.start) }
                Button("Keep Only This Section") {
                    editor.selectedSegmentID = segment.id
                    editor.keepSelectedSegment()
                }
                .disabled(editor.project.segments.count < 2)
                Button("Remove Section", role: .destructive) {
                    editor.selectedSegmentID = segment.id
                    editor.removeSelectedSegment()
                }
                .disabled(editor.project.segments.count < 2)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .contentShape(.rect)
        .onTapGesture {
            editor.selectedSegmentID = segment.id
            editor.seek(toSource: segment.start)
        }
        .accessibilityAction(named: "Select Section") {
            editor.selectedSegmentID = segment.id
            editor.seek(toSource: segment.start)
        }
    }
}

private struct CropInspector: View {
    let editor: EditorModel

    var body: some View {
        Section("Aspect Ratio") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(CropAspect.allCases) { aspect in
                    let selected = editor.project.cropAspect == aspect
                    Button {
                        editor.setCropAspect(aspect)
                    } label: {
                        Text(aspect.label)
                            .font(.callout)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .background(selected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: .rect(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
                    }
                }
            }
            .padding(.vertical, 4)
        }

        Section {
            let src = editor.sourceSize
            let crop = editor.project.crop
            PixelField(label: "X", value: crop.x * src.width, max: src.width) { v in
                var c = crop; c.x = v / src.width; editor.setCrop(c)
            }
            PixelField(label: "Y", value: crop.y * src.height, max: src.height) { v in
                var c = crop; c.y = v / src.height; editor.setCrop(c)
            }
            PixelField(label: "Width", value: crop.width * src.width, max: src.width) { v in
                var c = crop
                c.width = v / src.width
                if let r = editor.project.cropAspect.ratio(source: src) { c.height = v / r / src.height }
                editor.setCrop(c)
            }
            PixelField(label: "Height", value: crop.height * src.height, max: src.height) { v in
                var c = crop
                c.height = v / src.height
                if let r = editor.project.cropAspect.ratio(source: src) { c.width = v * r / src.width }
                editor.setCrop(c)
            }
        } header: {
            Text("Custom Size")
        } footer: {
            Text("Source is \(Format.resolution(width: Int(editor.sourceSize.width), height: Int(editor.sourceSize.height))). The original file is never changed.")
        }

        Section {
            Button("Reset Crop", role: .destructive) { editor.resetCrop() }
                .disabled(editor.project.crop.isFull)
        }
    }
}

private struct PixelField: View {
    let label: String
    let value: Double
    let max: Double
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField(label, text: $text)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .focused($focused)
                    .onSubmit(apply)
                Text("px").foregroundStyle(.secondary)
            }
        }
        .onAppear { text = "\(Int(value.rounded()))" }
        .onChange(of: value) { _, new in if !focused { text = "\(Int(new.rounded()))" } }
        .onChange(of: focused) { _, f in if !f { apply() } }
    }

    private func apply() {
        guard let v = Double(text.trimmingCharacters(in: .whitespaces)) else {
            text = "\(Int(value.rounded()))"
            return
        }
        commit(min(Swift.max(0, v), max))
    }
}

private struct TextInspector: View {
    let editor: EditorModel

    var body: some View {
        Section {
            ForEach(editor.project.texts) { text in
                let selected = editor.selectedTextID == text.id
                HStack {
                    Image(systemName: "textformat")
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(text.text.isEmpty ? "Empty" : text.text)
                            .lineLimit(1)
                            .fontWeight(selected ? .semibold : .regular)
                        Text("\(Format.preciseDuration(text.start)) – \(Format.preciseDuration(text.end))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(.rect)
                .onTapGesture {
                    editor.selectedTextID = text.id
                    if !text.isVisible(atSource: editor.currentSource) { editor.seek(toSource: text.start) }
                }
                .accessibilityAction(named: "Select Text") {
                    editor.selectedTextID = text.id
                    if !text.isVisible(atSource: editor.currentSource) { editor.seek(toSource: text.start) }
                }
            }
            Button {
                editor.addText()
            } label: {
                Label("Add Text at Playhead", systemImage: "plus")
            }
        } header: {
            Text("Text Overlays")
        }

        if let text = editor.selectedText {
            TextOverlayEditor(editor: editor, text: text)
        }
    }
}

private struct TextOverlayEditor: View {
    let editor: EditorModel
    let text: TextOverlay

    private static let families: [String] = {
        let preferred = ["Helvetica Neue", "Avenir Next", "Futura", "Gill Sans", "Georgia", "Menlo", "Impact",
                         "Chalkboard SE", "Marker Felt", "American Typewriter", "Rockwell", "Didot"]
        let available = Set(NSFontManager.shared.availableFontFamilies)
        return preferred.filter(available.contains)
    }()

    private static let allFamilies: [String] = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }
        .sorted()

    var body: some View {
        Section("Content") {
            TextField("Text", text: binding(\.text, field: "text"), axis: .vertical)
                .lineLimit(1...5)
        }

        Section("Style") {
            Picker("Font", selection: binding(\.fontName, field: "font")) {
                Text("System (SF Pro)").tag(TextRenderer.systemFontName)
                Divider()
                ForEach(Self.families, id: \.self) { Text($0).tag($0) }
                Divider()
                ForEach(Self.allFamilies.filter { !Self.families.contains($0) }, id: \.self) { Text($0).tag($0) }
            }
            LabeledContent("Size") {
                HStack {
                    Slider(value: binding(\.fontSize, field: "size"), in: 16...240)
                    Text("\(Int(text.fontSize))")
                        .monospacedDigit()
                        .frame(width: 32, alignment: .trailing)
                }
            }
            ColorPicker("Color", selection: colorBinding, supportsOpacity: false)
            Picker("Alignment", selection: binding(\.alignment, field: "align")) {
                Image(systemName: "text.alignleft").tag(TextAlignmentOption.leading)
                    .accessibilityLabel("Left")
                Image(systemName: "text.aligncenter").tag(TextAlignmentOption.center)
                    .accessibilityLabel("Center")
                Image(systemName: "text.alignright").tag(TextAlignmentOption.trailing)
                    .accessibilityLabel("Right")
            }
            .pickerStyle(.segmented)
            Toggle("Bold", isOn: binding(\.isBold, field: "bold"))
            Toggle("Shadow", isOn: binding(\.hasShadow, field: "shadow"))
        }

        Section {
            HStack {
                ForEach([("Top", 0.12), ("Middle", 0.5), ("Bottom", 0.88)], id: \.0) { name, y in
                    Button(name) {
                        editor.updateText(text.id, field: "preset") { $0.position = CGPoint(x: 0.5, y: y) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            LabeledContent("Horizontal") {
                Slider(value: binding(\.centerX, field: "x"), in: 0...1)
            }
            LabeledContent("Vertical") {
                Slider(value: binding(\.centerY, field: "y"), in: 0...1)
            }
        } header: {
            Text("Position")
        } footer: {
            Text("You can also drag the text on the video.")
        }

        Section("Timing") {
            LabeledContent("Appears") {
                HStack {
                    Text(Format.preciseDuration(text.start)).monospacedDigit()
                    Button("Set to Playhead") {
                        let s = editor.currentSource
                        editor.updateText(text.id, field: "start") { t in
                            t.start = min(s, t.end - 0.1)
                        }
                    }
                    .controlSize(.small)
                }
            }
            LabeledContent("Disappears") {
                HStack {
                    Text(Format.preciseDuration(text.end)).monospacedDigit()
                    Button("Set to Playhead") {
                        let s = editor.currentSource
                        editor.updateText(text.id, field: "end") { t in
                            t.end = max(s, t.start + 0.1)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }

        Section {
            Button("Delete Text", role: .destructive) { editor.removeText(text.id) }
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<TextOverlay, T>, field: String) -> Binding<T> {
        Binding(
            get: { editor.project.texts.first { $0.id == text.id }?[keyPath: keyPath] ?? text[keyPath: keyPath] },
            set: { value in editor.updateText(text.id, field: field) { $0[keyPath: keyPath] = value } }
        )
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { Color(cgColor: text.color.cgColor) },
            set: { color in
                let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
                editor.updateText(text.id, field: "color") {
                    $0.color = RGBAColor(red: ns.redComponent, green: ns.greenComponent, blue: ns.blueComponent, alpha: 1)
                }
            }
        )
    }
}
