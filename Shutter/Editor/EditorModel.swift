import AVFoundation
import Observation

enum EditorTool: String, CaseIterable, Identifiable {
    case trim, crop, text

    var id: String { rawValue }
    var title: String {
        switch self {
        case .trim: "Trim"
        case .crop: "Crop"
        case .text: "Text"
        }
    }

    var symbol: String {
        switch self {
        case .trim: "timeline.selection"
        case .crop: "crop"
        case .text: "textformat"
        }
    }
}

/// State and operations for one editing session. The preview player always shows the project's
/// composition; crop and text changes reach it through `PreviewState` without a rebuild, while
/// segment changes rebuild the player item.
@MainActor
@Observable
final class EditorModel {
    let clipID: UUID
    let url: URL
    let clipName: String
    let audioStems: [AudioTrack]?

    private(set) var project: EditProject
    var tool: EditorTool = .trim {
        didSet {
            guard tool != oldValue else { return }
            if (oldValue == .crop) != (tool == .crop) { scheduleRebuild() } else { refreshFrame() }
        }
    }
    var selectedSegmentID: UUID?
    var selectedTextID: UUID?

    private(set) var source: EditSource?
    private(set) var renderSize = CGSize(width: 1920, height: 1080)
    private(set) var currentSource: Double = 0
    private(set) var isPlaying = false
    private(set) var loadError: String?
    private(set) var strip: [Int: CGImage] = [:]
    private(set) var scrubImage: CGImage?
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// One entry per editable audio track: its stem, or nil for mixed audio. Empty when silent.
    private(set) var audioLayout: [AudioTrack?] = []
    /// Source seconds, sorted.
    private(set) var markers: [Double]

    var exportProgress: Double?
    var exportError: String?
    var exportedURL: URL?

    let stripCount = 28

    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored var persist: ((EditProject) -> Void)?
    @ObservationIgnored var persistMarkers: (([Double]) -> Void)?
    @ObservationIgnored private let preview: PreviewState
    @ObservationIgnored private var builtSegments: [TimeSegment] = []
    @ObservationIgnored private var builtConfiguration: AVVideoComposition.Configuration?
    @ObservationIgnored private var builtAudioTracks: [(id: CMPersistentTrackID, stem: AudioTrack?)] = []
    @ObservationIgnored private var unmutedVolumes: [AudioTrack?: Double] = [:]
    @ObservationIgnored private var timeObserver: Any?
    /// Markers live on the clip rather than in the project, but undo treats them as part of the edit.
    private struct Snapshot {
        var project: EditProject
        var markers: [Double]
    }

    @ObservationIgnored private var undoStack: [Snapshot] = []
    @ObservationIgnored private var redoStack: [Snapshot] = []
    @ObservationIgnored private var lastCoalesceKey: String?
    @ObservationIgnored private var lastCoalesceTime = Date.distantPast
    @ObservationIgnored private var dragOrigin: EditProject?
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var stripTask: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var scrubTarget: Double?
    @ObservationIgnored private var scrubbing = false

    init(clip: Clip) {
        clipID = clip.id
        url = clip.url
        clipName = clip.name
        audioStems = clip.audioStems
        markers = (clip.markers ?? []).sorted()
        let project = clip.project ?? EditProject(duration: clip.duration)
        self.project = project
        preview = PreviewState(project: project)
        player.actionAtItemEnd = .pause
    }

    var outputTime: Double { project.outputTime(forSource: currentSource) ?? 0 }
    var sourceSize: CGSize { source?.naturalSize ?? CGSize(width: 1920, height: 1080) }
    var frameDuration: Double { 1 / Double(source?.frameRate ?? 30) }
    var selectedText: TextOverlay? { project.texts.first { $0.id == selectedTextID } }
    var stems: [AudioTrack] { audioLayout.compactMap { $0 } }

    // MARK: Lifecycle

    func load() async {
        do {
            let source = try await EditSource.load(url)
            self.source = source
            audioLayout = source.audioInputs(stems: audioStems).map(\.stem)
            // A clip edited before its file changed length (shouldn't happen, but files can be replaced).
            if abs(project.sourceDuration - source.duration) > 0.05 {
                Log.editor.notice("Source duration changed; resetting timing")
                project.sourceDuration = source.duration
                project.segments = project.segments
                    .map { TimeSegment(id: $0.id, start: min($0.start, source.duration), end: min($0.end, source.duration)) }
                    .filter { $0.duration >= EditProject.minimumSegment }
                if project.segments.isEmpty { project.resetTiming() }
            }
            installTimeObserver()
            loadStrip()
            await rebuild()
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Log.editor.error("Editor load failed: \(self.loadError ?? "", privacy: .public)")
        }
    }

    func teardown() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        stripTask?.cancel()
        rebuildTask?.cancel()
        flushSave()
    }

    // MARK: Editing

    /// Applies an edit. Changes that touch timing rebuild the player item; crop/text just redraw.
    /// `coalesce` groups rapid edits to the same field (typing) into one undo step.
    func apply(coalesce key: String? = nil, _ change: (inout EditProject) -> Void) {
        var next = project
        change(&next)
        guard next != project else { return }
        next.touch()

        if dragOrigin == nil {
            let now = Date()
            let merge = key != nil && key == lastCoalesceKey && now.timeIntervalSince(lastCoalesceTime) < 1.5
            if !merge { pushUndo() }
            lastCoalesceKey = key
            lastCoalesceTime = now
        }
        commit(next)
    }

    func beginDrag() {
        guard dragOrigin == nil else { return }
        dragOrigin = project
        lastCoalesceKey = nil
    }

    func endDrag() {
        guard let origin = dragOrigin else { return }
        dragOrigin = nil
        scrubImage = nil
        if origin != project {
            undoStack.append(Snapshot(project: origin, markers: markers))
            redoStack.removeAll()
            updateUndoState()
        }
        if origin.segments != project.segments { scheduleRebuild() }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(Snapshot(project: project, markers: markers))
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(project: project, markers: markers))
        restore(next)
    }

    private func pushUndo() {
        undoStack.append(Snapshot(project: project, markers: markers))
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func restore(_ snapshot: Snapshot) {
        lastCoalesceKey = nil
        if snapshot.markers != markers { setMarkers(snapshot.markers) }
        commit(snapshot.project)
    }

    private func commit(_ next: EditProject) {
        let old = project
        project = next
        updateUndoState()
        preview.update(project: next, showFullFrame: tool == .crop)
        if let id = selectedSegmentID, !next.segments.contains(where: { $0.id == id }) { selectedSegmentID = nil }
        if let id = selectedTextID, !next.texts.contains(where: { $0.id == id }) { selectedTextID = nil }

        if old.gameVolume != next.gameVolume || old.micVolume != next.micVolume {
            player.currentItem?.audioMix = CompositionBuilder.audioMix(for: builtAudioTracks, project: next)
        }

        let timingChanged = old.segments != next.segments
        let cropChanged = old.crop != next.crop
        if dragOrigin == nil && (timingChanged || (cropChanged && tool != .crop)) {
            scheduleRebuild()
        } else {
            refreshFrame()
        }
        scheduleSave()
    }

    private func updateUndoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: Operations

    func splitAtPlayhead() {
        apply { $0.split(atSource: currentSource) }
        selectedSegmentID = project.segmentIndex(atSource: currentSource).map { project.segments[$0].id }
    }

    func removeSelectedSegment() {
        guard let id = selectedSegmentID ?? project.segmentIndex(atSource: currentSource).map({ project.segments[$0].id }) else { return }
        apply { $0.removeSegment(id: id) }
    }

    func keepSelectedSegment() {
        guard let id = selectedSegmentID else { return }
        apply { $0.keepOnly(id: id) }
    }

    func setStartAtPlayhead() {
        let s = currentSource
        let end = project.segments.last?.end ?? project.sourceDuration
        guard end - s >= EditProject.minimumSegment else { return }
        apply { p in
            do { try p.trim(start: s, end: end) } catch { Log.editor.error("\(error.localizedDescription, privacy: .public)") }
        }
    }

    func setEndAtPlayhead() {
        let s = currentSource
        let start = project.segments.first?.start ?? 0
        guard s - start >= EditProject.minimumSegment else { return }
        apply { p in
            do { try p.trim(start: start, end: s) } catch { Log.editor.error("\(error.localizedDescription, privacy: .public)") }
        }
    }

    func moveEdge(of id: UUID, leading: Bool, to s: Double) {
        apply { $0.moveEdge(of: id, leading: leading, to: s) }
        if let seg = project.segments.first(where: { $0.id == id }) {
            showScrubFrame(at: leading ? seg.start : seg.end)
        }
    }

    func resetTiming() {
        apply { $0.resetTiming() }
    }

    func setCrop(_ crop: CropRect) {
        apply(coalesce: "crop") { $0.crop = crop.clamped() }
    }

    func setCropAspect(_ aspect: CropAspect) {
        apply { p in
            p.cropAspect = aspect
            if let ratio = aspect.ratio(source: sourceSize) {
                p.crop = CropRect.centered(aspect: ratio, sourceSize: sourceSize)
            }
        }
    }

    func resetCrop() {
        apply { p in
            p.crop = .full
            p.cropAspect = .free
        }
    }

    func addText() {
        // Keep the new text inside what's kept: near the end, start it earlier rather than past the cut.
        let outStart = min(outputTime, max(0, project.outputDuration - 1))
        let start = project.sourceTime(forOutput: outStart)
        let end = project.sourceTime(forOutput: min(project.outputDuration, outStart + 4))
        let overlay = TextOverlay(start: start, end: max(end, start + 0.5))
        apply { $0.texts.append(overlay) }
        selectedTextID = overlay.id
    }

    func updateText(_ id: UUID, field: String, _ change: (inout TextOverlay) -> Void) {
        apply(coalesce: "text-\(id)-\(field)") { p in
            guard let i = p.texts.firstIndex(where: { $0.id == id }) else { return }
            change(&p.texts[i])
            p.texts[i].end = max(p.texts[i].end, p.texts[i].start + 0.1)
        }
    }

    func removeText(_ id: UUID) {
        apply { $0.texts.removeAll { $0.id == id } }
    }

    /// `stem` nil means the clip's only (mixed) audio.
    func setVolume(_ v: Double, for stem: AudioTrack?) {
        apply(coalesce: "volume-\(stem?.rawValue ?? "mix")") { $0.setVolume(v, for: stem) }
    }

    func toggleMute(_ stem: AudioTrack?) {
        let v = project.volume(for: stem)
        if v > 0 { unmutedVolumes[stem] = v }
        let next = v > 0 ? 0 : unmutedVolumes[stem] ?? 1
        apply { $0.setVolume(next, for: stem) }
    }

    // MARK: Markers

    func addMarker() {
        let s = currentSource
        guard !markers.contains(where: { abs($0 - s) < 0.05 }) else { return }
        pushUndo()
        lastCoalesceKey = nil
        setMarkers(markers + [s])
        updateUndoState()
    }

    func removeMarker(_ t: Double) {
        guard markers.contains(t) else { return }
        pushUndo()
        lastCoalesceKey = nil
        setMarkers(markers.filter { $0 != t })
        updateUndoState()
    }

    func jumpToMarker(forward: Bool) {
        guard let m = project.marker(in: markers, from: currentSource, forward: forward) else { return }
        seek(toSource: m)
    }

    private func setMarkers(_ new: [Double]) {
        markers = new.sorted()
        persistMarkers?(markers)
    }

    // MARK: Playback

    func togglePlay() {
        if isPlaying {
            player.pause()
        } else {
            if outputTime >= project.outputDuration - 0.05 { seek(toSource: project.segments.first?.start ?? 0) }
            player.play()
        }
        isPlaying = !isPlaying
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func seek(toSource s: Double) {
        let target = project.nearestKeptSource(min(max(0, s), project.sourceDuration))
        currentSource = target
        let t = Self.outputTime(forSource: target, segments: builtSegments) ?? 0
        player.seek(to: CMTime(seconds: t, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(frames: Int) {
        pause()
        seek(toSource: currentSource + Double(frames) * frameDuration)
    }

    func jumpToStart() { seek(toSource: project.segments.first?.start ?? 0) }
    func jumpToEnd() { seek(toSource: (project.segments.last?.end ?? project.sourceDuration) - frameDuration) }

    /// Shows a still of the source at `s` over the preview, used while dragging trim handles into
    /// ranges the current composition doesn't contain.
    func showScrubFrame(at s: Double) {
        scrubTarget = s
        guard !scrubbing, let asset = source?.asset else { return }
        scrubbing = true
        Task {
            while let t = scrubTarget {
                scrubTarget = nil
                do {
                    let image = try await Self.stillFrame(asset, at: t)
                    if dragOrigin != nil { scrubImage = image }
                } catch {
                    Log.editor.debug("Scrub frame failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            scrubbing = false
        }
    }

    // MARK: Export

    func export(settings: ExportSettings, to destination: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        pause()
        exportError = nil
        exportedURL = nil
        exportProgress = 0
        let project = project, source = url, stems = audioStems
        exportTask = Task {
            do {
                try await VideoExporter.export(source: source, project: project, settings: settings, to: destination, stems: stems) { p in
                    Task { @MainActor in
                        if let current = self.exportProgress, p > current { self.exportProgress = p }
                    }
                }
                exportedURL = destination
                exportProgress = nil
                completion(.success(destination))
            } catch {
                exportProgress = nil
                if !(error is CancellationError) {
                    exportError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
                completion(.failure(error))
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    // MARK: Internals

    private func installTimeObserver() {
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.dragOrigin == nil else { return }
                self.currentSource = CompositionBuilder.sourceTime(forOutput: time.seconds, segments: self.builtSegments)
                let playing = self.player.timeControlStatus != .paused
                if playing != self.isPlaying { self.isPlaying = playing }
            }
        }
    }

    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            await rebuild()
        }
    }

    private func rebuild() async {
        guard let source else { return }
        let fullFrame = tool == .crop
        let size = CompositionBuilder.previewSize(project: project, sourceSize: source.naturalSize, fullFrame: fullFrame)
        preview.update(project: project, showFullFrame: fullFrame)
        let wasPlaying = isPlaying
        do {
            let built = try await CompositionBuilder.build(source: source, project: project, renderSize: size,
                                                           preview: preview, stems: audioStems)
            guard !Task.isCancelled else { return }
            let item = AVPlayerItem(asset: built.composition)
            item.videoComposition = built.videoComposition
            // Volumes may have moved while building.
            item.audioMix = CompositionBuilder.audioMix(for: built.audioTracks, project: project)
            builtSegments = project.segments
            builtConfiguration = built.configuration
            builtAudioTracks = built.audioTracks
            renderSize = size
            let kept = project.nearestKeptSource(currentSource)
            let t = Self.outputTime(forSource: kept, segments: builtSegments) ?? 0
            player.replaceCurrentItem(with: item)
            await player.seek(to: CMTime(seconds: t, preferredTimescale: 60_000), toleranceBefore: .zero, toleranceAfter: .zero)
            currentSource = kept
            if wasPlaying { player.play() }
            loadError = nil
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Log.editor.error("Rebuild failed: \(self.loadError ?? "", privacy: .public)")
        }
    }

    /// Re-renders the current frame after a crop/text change while paused. A paused player keeps
    /// showing its last composited frame, even across a seek to the same time; giving the item a
    /// fresh (identical) video composition makes it composite again with the new state.
    private func refreshFrame() {
        preview.update(project: project, showFullFrame: tool == .crop)
        guard !isPlaying, let item = player.currentItem, let config = builtConfiguration else { return }
        item.videoComposition = AVVideoComposition(configuration: config)
    }

    private func loadStrip() {
        guard let source else { return }
        let count = stripCount
        stripTask = Task {
            for await (i, image) in ThumbnailGenerator.strip(for: source.url, duration: source.duration, count: count, height: 64) {
                strip[i] = image
            }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            persist?(project)
        }
    }

    private func flushSave() {
        if saveTask != nil {
            saveTask?.cancel()
            saveTask = nil
            persist?(project)
        }
    }

    nonisolated private static func stillFrame(_ asset: AVURLAsset, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    private static func outputTime(forSource s: Double, segments: [TimeSegment]) -> Double? {
        var offset = 0.0
        for seg in segments {
            if s >= seg.start && s <= seg.end { return offset + (s - seg.start) }
            offset += seg.duration
        }
        return nil
    }
}
