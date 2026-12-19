import AVFoundation
import Testing
@testable import Shutter

@Suite("Edit project")
struct EditProjectTests {
    @Test func startsAsTheWholeClip() {
        let p = EditProject(duration: 10)
        #expect(p.segments.count == 1)
        #expect(p.outputDuration == 10)
        #expect(!p.hasChanges)
    }

    @Test func splitCreatesTwoContiguousSegments() {
        var p = EditProject(duration: 10)
        let ok1 = p.split(atSource: 4)
        #expect(ok1)
        #expect(p.segments.map(\.start) == [0, 4])
        #expect(p.segments.map(\.end) == [4, 10])
        #expect(p.outputDuration == 10)
        #expect(p.hasChanges)
    }

    @Test func splitTooCloseToAnEdgeIsRejected() {
        var p = EditProject(duration: 10)
        let ok2 = p.split(atSource: 0.05)
        #expect(!ok2)
        let ok3 = p.split(atSource: 9.97)
        #expect(!ok3)
        #expect(p.segments.count == 1)
    }

    @Test func removingAMiddleSectionJoinsTheRest() {
        var p = EditProject(duration: 10)
        p.split(atSource: 3)
        p.split(atSource: 6)
        let middle = p.segments[1].id
        let ok4 = p.removeSegment(id: middle)
        #expect(ok4)
        #expect(p.outputDuration == 7)
        #expect(p.sourceTime(forOutput: 2.5) == 2.5)
        #expect(p.sourceTime(forOutput: 3.5) == 6.5)
        #expect(p.outputTime(forSource: 4) == nil)
        #expect(p.outputTime(forSource: 7) == 4)
    }

    @Test func lastSegmentCantBeRemoved() {
        var p = EditProject(duration: 10)
        let ok5 = p.removeSegment(id: p.segments[0].id)
        #expect(!ok5)
    }

    @Test func keepOnlyRetainsOneSection() {
        var p = EditProject(duration: 10)
        p.split(atSource: 2)
        p.split(atSource: 5)
        p.keepOnly(id: p.segments[1].id)
        #expect(p.segments.count == 1)
        #expect(p.segments[0].start == 2 && p.segments[0].end == 5)
    }

    @Test func edgesCantOverlapNeighboursOrCollapse() {
        var p = EditProject(duration: 10)
        p.split(atSource: 5)
        let second = p.segments[1].id
        p.moveEdge(of: second, leading: true, to: 1)
        #expect(p.segments[1].start == 5, "can't move into the previous section")
        p.moveEdge(of: second, leading: true, to: 9.99)
        #expect(abs(p.segments[1].start - (10 - EditProject.minimumSegment)) < 0.0001)
        p.moveEdge(of: second, leading: false, to: 20)
        #expect(p.segments[1].end == 10)
        #expect(throws: Never.self) { try p.validate() }
    }

    @Test func trimDropsOutsideSegments() throws {
        var p = EditProject(duration: 10)
        p.split(atSource: 2)
        p.split(atSource: 8)
        try p.trim(start: 3, end: 7)
        #expect(p.segments.count == 1)
        #expect(p.segments[0].start == 3 && p.segments[0].end == 7)
    }

    @Test func emptyTrimThrows() {
        let p = EditProject(duration: 10)
        #expect(throws: ShutterError.self) {
            var q = p
            try q.trim(start: 5, end: 5.01)
        }
    }

    @Test func nearestKeptSnapsOutOfRemovedRanges() {
        var p = EditProject(duration: 10)
        p.split(atSource: 3)
        p.split(atSource: 6)
        p.removeSegment(id: p.segments[1].id)
        #expect(p.nearestKeptSource(3.4) == 3)
        #expect(p.nearestKeptSource(5.8) == 6)
        #expect(p.nearestKeptSource(1) == 1)
    }

    @Test func cropAspectFitsInsideFrame() {
        let square = CropRect.centered(aspect: 1, sourceSize: CGSize(width: 1920, height: 1080))
        let pixelWidth = square.width * 1920
        let pixelHeight = square.height * 1080
        #expect(abs(pixelWidth - pixelHeight) < 0.5)
        #expect(square.height == 1)
        let vertical = CropRect.centered(aspect: 9.0 / 16, sourceSize: CGSize(width: 1920, height: 1080))
        #expect(abs(vertical.x + vertical.width / 2 - 0.5) < 0.0001)
        let clamped = CropRect(x: 0.9, y: -0.2, width: 0.5, height: 0.01).clamped()
        #expect(clamped.x + clamped.width <= 1 && clamped.y >= 0 && clamped.height >= 0.05)
    }

    @Test func projectRoundTripsThroughJSON() throws {
        var p = EditProject(duration: 12)
        p.split(atSource: 5)
        p.crop = CropRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        p.texts.append(TextOverlay(text: "GG", start: 1, end: 3))
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(EditProject.self, from: data)
        #expect(back == p)
    }

    @Test func projectFromBeforeVolumesDecodesAtFullVolume() throws {
        let json = """
        {"sourceDuration":10,"segments":[{"id":"0E0E7F4C-2B7B-4C8E-9B49-2F7D1E8D4A11","start":0,"end":10}],
         "crop":{"x":0,"y":0,"width":1,"height":1},"cropAspect":"free","texts":[],"modifiedAt":788000000}
        """
        let p = try JSONDecoder().decode(EditProject.self, from: Data(json.utf8))
        #expect(p.gameVolume == 1 && p.micVolume == 1)
        #expect(!p.hasAudioChanges && !p.hasChanges)
    }

    @Test func volumesAreClampedAndCountAsEdits() throws {
        var p = EditProject(duration: 10)
        p.setVolume(3, for: .system)
        p.setVolume(-1, for: .microphone)
        #expect(p.gameVolume == 2 && p.micVolume == 0)
        p.setVolume(0.5, for: nil)
        #expect(p.volume(for: nil) == 0.5 && p.volume(for: .system) == 0.5)
        #expect(p.hasAudioChanges && p.hasChanges)
        let back = try JSONDecoder().decode(EditProject.self, from: JSONEncoder().encode(p))
        #expect(back.gameVolume == 0.5 && back.micVolume == 0)
    }

    @Test func audioMixFollowsStemVolumes() throws {
        var p = EditProject(duration: 10)
        #expect(CompositionBuilder.audioMix(for: [(id: 2, stem: .system)], project: p) == nil)
        p.gameVolume = 1.5
        p.micVolume = 0
        let mix = try #require(CompositionBuilder.audioMix(for: [(id: 2, stem: .system), (id: 3, stem: .microphone), (id: 4, stem: nil)], project: p))
        var volumes: [CMPersistentTrackID: Float] = [:]
        for params in mix.inputParameters {
            var start: Float = -1, end: Float = -1
            var range = CMTimeRange.zero
            _ = params.getVolumeRamp(for: .zero, startVolume: &start, endVolume: &end, timeRange: &range)
            volumes[params.trackID] = start
        }
        #expect(volumes == [2: 1.5, 3: 0, 4: 1.5])
    }

    @Test func markerJumpsSkipCutRanges() {
        var p = EditProject(duration: 10)
        p.split(atSource: 3)
        p.split(atSource: 6)
        p.removeSegment(id: p.segments[1].id)
        let markers = [1, 4, 5, 8.0]
        #expect(p.marker(in: markers, from: 0, forward: true) == 1)
        #expect(p.marker(in: markers, from: 1, forward: true) == 8, "markers at 4 and 5 were cut")
        #expect(p.marker(in: markers, from: 8, forward: false) == 1)
        #expect(p.marker(in: markers, from: 8.02, forward: false) == 1, "a marker right at the playhead is skipped")
        #expect(p.marker(in: markers, from: 8, forward: true) == nil)
        #expect(p.marker(in: [], from: 2, forward: false) == nil)
    }
}

@MainActor
@Suite("Editor undo")
struct EditorUndoTests {
    func makeEditor(markers: [Double]) -> (EditorModel, () -> [[Double]]) {
        var clip = Clip(id: UUID(), name: "Test", filePath: "/nonexistent.mp4", thumbnailPath: nil, createdAt: Date(),
                        duration: 10, width: 1920, height: 1080, frameRate: 60, fileSize: 0)
        clip.markers = markers
        let editor = EditorModel(clip: clip)
        var saved: [[Double]] = []
        editor.persistMarkers = { saved.append($0) }
        return (editor, { saved })
    }

    @Test func markerChangesUndoAndRedo() {
        let (editor, saved) = makeEditor(markers: [2, 5])
        editor.addMarker()
        #expect(editor.markers == [0, 2, 5])
        #expect(editor.canUndo)
        editor.undo()
        #expect(editor.markers == [2, 5])
        editor.redo()
        #expect(editor.markers == [0, 2, 5])
        editor.removeMarker(2)
        #expect(editor.markers == [0, 5])
        editor.undo()
        #expect(editor.markers == [0, 2, 5])
        #expect(saved().last == [0, 2, 5], "undo is saved to the clip too")
    }

    @Test func markersAndEditsShareOneHistory() {
        let (editor, _) = makeEditor(markers: [])
        editor.setCrop(CropRect(x: 0, y: 0, width: 0.5, height: 0.5))
        editor.addMarker()
        editor.undo()
        #expect(editor.markers.isEmpty)
        #expect(!editor.project.crop.isFull, "the crop is a separate, earlier step")
        editor.undo()
        #expect(editor.project.crop.isFull)
        #expect(!editor.canUndo)
    }
}
