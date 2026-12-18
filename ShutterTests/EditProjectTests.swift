import Foundation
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
}
