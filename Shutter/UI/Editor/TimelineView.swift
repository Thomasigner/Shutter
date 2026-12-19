import SwiftUI

/// Source-time timeline: the thumbnail strip spans the whole recording, kept sections are framed
/// with draggable edges, removed ranges are dimmed, text overlays sit in lanes underneath, and
/// markers are flagged above.
struct TimelineView: View {
    let editor: EditorModel

    private let stripHeight: CGFloat = 58
    private let laneHeight: CGFloat = 7
    private let laneSpacing: CGFloat = 4
    private let markerHeight: CGFloat = 12

    var body: some View {
        let lanes = CGFloat(editor.project.texts.count)
        VStack(spacing: 4) {
            GeometryReader { geo in
                RulerView(duration: editor.project.sourceDuration, width: geo.size.width)
            }
            .frame(height: 16)

            if !editor.markers.isEmpty {
                GeometryReader { geo in
                    markerFlags(width: geo.size.width)
                }
                .frame(height: markerHeight)
            }

            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .topLeading) {
                    strip(width: width)
                    removedRanges(width: width)
                    markerLines(width: width)
                    ForEach(Array(editor.project.segments.enumerated()), id: \.element.id) { index, segment in
                        SegmentFrame(editor: editor, segment: segment, index: index, width: width, height: stripHeight)
                    }
                    textLanes(width: width)
                    playhead(width: width, height: stripHeight + lanes * (laneHeight + laneSpacing) + 6)
                }
                .coordinateSpace(.named("timeline"))
                .contentShape(.rect)
                .gesture(scrubGesture(width: width))
            }
            .frame(height: stripHeight + lanes * (laneHeight + laneSpacing) + 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
    }

    private func strip(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<editor.stripCount, id: \.self) { i in
                ZStack {
                    Rectangle().fill(.quaternary)
                    if let image = editor.strip[i] {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    }
                }
                .frame(width: width / CGFloat(editor.stripCount), height: stripHeight)
                .clipped()
            }
        }
        .clipShape(.rect(cornerRadius: 8))
    }

    private func removedRanges(width: CGFloat) -> some View {
        let d = max(editor.project.sourceDuration, 0.001)
        return ForEach(gaps(), id: \.lowerBound) { gap in
            Rectangle()
                .fill(.black.opacity(0.62))
                .overlay {
                    Image(systemName: "scissors")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                        .opacity((gap.upperBound - gap.lowerBound) / d * width > 24 ? 1 : 0)
                }
                .frame(width: max(0, (gap.upperBound - gap.lowerBound) / d * width), height: stripHeight)
                .offset(x: gap.lowerBound / d * width)
                .allowsHitTesting(false)
        }
    }

    private func markerFlags(width: CGFloat) -> some View {
        let d = max(editor.project.sourceDuration, 0.001)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(editor.markers.enumerated()), id: \.offset) { i, t in
                let kept = editor.project.outputTime(forSource: t) != nil
                MarkerFlag()
                    .fill(Color.orange.opacity(kept ? 1 : 0.45))
                    .frame(width: 9, height: markerHeight)
                    .contentShape(.rect.inset(by: -4))
                    .offset(x: t / d * width - 4.5)
                    .onTapGesture { editor.seek(toSource: t) }
                    .contextMenu {
                        Button("Remove Marker", role: .destructive) { editor.removeMarker(t) }
                    }
                    .help("Marker \(i + 1), \(Format.preciseDuration(t))")
                    .accessibilityElement()
                    .accessibilityLabel("Marker \(i + 1), \(Format.preciseDuration(t))")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { editor.seek(toSource: t) }
                    .accessibilityAction(named: "Remove Marker") { editor.removeMarker(t) }
            }
        }
        .frame(width: width, height: markerHeight, alignment: .topLeading)
    }

    private func markerLines(width: CGFloat) -> some View {
        let d = max(editor.project.sourceDuration, 0.001)
        return ForEach(Array(editor.markers.enumerated()), id: \.offset) { _, t in
            Rectangle()
                .fill(Color.orange.opacity(editor.project.outputTime(forSource: t) != nil ? 0.9 : 0.4))
                .frame(width: 1.5, height: stripHeight)
                .shadow(color: .black.opacity(0.4), radius: 0.5)
                .offset(x: t / d * width - 0.75)
                .allowsHitTesting(false)
        }
    }

    private func textLanes(width: CGFloat) -> some View {
        let d = max(editor.project.sourceDuration, 0.001)
        return ForEach(Array(editor.project.texts.enumerated()), id: \.element.id) { i, text in
            let selected = editor.selectedTextID == text.id
            Capsule()
                .fill(selected ? Color.accentColor : Color.purple.opacity(0.7))
                .frame(width: max(4, (text.end - text.start) / d * width), height: laneHeight)
                .offset(x: text.start / d * width, y: stripHeight + 6 + CGFloat(i) * (laneHeight + laneSpacing))
                .onTapGesture {
                    editor.tool = .text
                    editor.selectedTextID = text.id
                }
                .help(text.text)
        }
    }

    private func playhead(width: CGFloat, height: CGFloat) -> some View {
        let d = max(editor.project.sourceDuration, 0.001)
        let x = editor.currentSource / d * width
        return ZStack(alignment: .top) {
            Rectangle()
                .fill(.white)
                .frame(width: 2, height: height)
                .shadow(color: .black.opacity(0.5), radius: 1)
            Circle()
                .fill(.white)
                .frame(width: 10, height: 10)
                .shadow(color: .black.opacity(0.4), radius: 1.5)
                .offset(y: -5)
        }
        .frame(width: 10)
        .offset(x: x - 5)
        .allowsHitTesting(false)
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
            .onChanged { value in
                let s = value.location.x / width * editor.project.sourceDuration
                if editor.isPlaying { editor.pause() }
                editor.seek(toSource: s)
            }
            .onEnded { value in
                let s = value.location.x / width * editor.project.sourceDuration
                if abs(value.translation.width) < 3, let i = editor.project.segmentIndex(atSource: s) {
                    editor.selectedSegmentID = editor.project.segments[i].id
                }
            }
    }

    private func gaps() -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var cursor = 0.0
        for seg in editor.project.segments {
            if seg.start - cursor > 0.001 { result.append(cursor...seg.start) }
            cursor = seg.end
        }
        if editor.project.sourceDuration - cursor > 0.001 { result.append(cursor...editor.project.sourceDuration) }
        return result
    }
}

private struct SegmentFrame: View {
    let editor: EditorModel
    let segment: TimeSegment
    let index: Int
    let width: CGFloat
    let height: CGFloat

    private let handleWidth: CGFloat = 10

    var body: some View {
        let d = max(editor.project.sourceDuration, 0.001)
        let x = segment.start / d * width
        let w = max(handleWidth * 2, segment.duration / d * width)
        let selected = editor.selectedSegmentID == segment.id
        let tint = Color.yellow

        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(tint, lineWidth: selected ? 4 : 3)
            HStack(spacing: 0) {
                handle(leading: true, tint: tint)
                Spacer(minLength: 0)
                handle(leading: false, tint: tint)
            }
        }
        .frame(width: w, height: height)
        .offset(x: x)
        .accessibilityElement()
        .accessibilityLabel("Section \(index + 1), \(Format.preciseDuration(segment.start)) to \(Format.preciseDuration(segment.end))")
    }

    private func handle(leading: Bool, tint: Color) -> some View {
        UnevenRoundedRectangle(cornerRadii: leading
            ? .init(topLeading: 8, bottomLeading: 8)
            : .init(bottomTrailing: 8, topTrailing: 8))
            .fill(tint)
            .frame(width: handleWidth)
            .overlay {
                Capsule().fill(.black.opacity(0.55)).frame(width: 2, height: 16)
            }
            .contentShape(.rect.inset(by: -6))
            .pointerStyle(.columnResize)
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("timeline"))
                    .onChanged { value in
                        editor.beginDrag()
                        if editor.isPlaying { editor.pause() }
                        editor.selectedSegmentID = segment.id
                        let s = value.location.x / width * editor.project.sourceDuration
                        editor.moveEdge(of: segment.id, leading: leading, to: s)
                    }
                    .onEnded { _ in
                        editor.endDrag()
                        if let seg = editor.project.segments.first(where: { $0.id == segment.id }) {
                            editor.seek(toSource: leading ? seg.start : max(seg.start, seg.end - editor.frameDuration))
                        }
                    }
            )
            .help(leading ? "Drag to trim the start" : "Drag to trim the end")
    }
}

/// A marker tab pointing down at its time.
private struct MarkerFlag: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - r.width / 2))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY - r.width / 2))
            p.closeSubpath()
        }
    }
}

private struct RulerView: View {
    let duration: Double
    let width: CGFloat

    var body: some View {
        Canvas { ctx, size in
            guard duration > 0, width > 0 else { return }
            let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120]
            let major = steps.first { $0 / duration * width >= 70 } ?? 120
            let minor = major / 5
            var t = 0.0
            while t <= duration + 0.0001 {
                let x = t / duration * width
                let isMajor = abs(t / major - (t / major).rounded()) < 0.001
                let h: CGFloat = isMajor ? 6 : 3
                ctx.fill(Path(CGRect(x: x, y: size.height - h, width: 1, height: h)), with: .color(.secondary.opacity(isMajor ? 0.8 : 0.4)))
                if isMajor && x < width - 24 {
                    ctx.draw(Text(Format.duration(t)).font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: x + 2, y: 5), anchor: .leading)
                }
                t += minor
            }
        }
    }
}
