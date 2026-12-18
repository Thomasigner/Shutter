import SwiftUI

/// Crop rectangle over the full source frame. Drag inside to move, corners/edges to resize.
/// With a fixed aspect ratio the rectangle keeps that ratio in pixels.
struct CropOverlay: View {
    let editor: EditorModel
    @State private var origin: CropRect?

    private enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var unit: UnitPoint {
            switch self {
            case .topLeft: .topLeading
            case .top: .top
            case .topRight: .topTrailing
            case .right: .trailing
            case .bottomRight: .bottomTrailing
            case .bottom: .bottom
            case .bottomLeft: .bottomLeading
            case .left: .leading
            }
        }
        var movesLeft: Bool { [.topLeft, .left, .bottomLeft].contains(self) }
        var movesRight: Bool { [.topRight, .right, .bottomRight].contains(self) }
        var movesTop: Bool { [.topLeft, .top, .topRight].contains(self) }
        var movesBottom: Bool { [.bottomLeft, .bottom, .bottomRight].contains(self) }
        var isCorner: Bool { [.topLeft, .topRight, .bottomLeft, .bottomRight].contains(self) }
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let crop = editor.project.crop
            let rect = CGRect(x: crop.x * size.width, y: crop.y * size.height,
                              width: crop.width * size.width, height: crop.height * size.height)
            ZStack(alignment: .topLeading) {
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: size))
                    p.addRect(rect)
                }
                .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                thirds(rect)

                Rectangle()
                    .strokeBorder(.white, lineWidth: 1.5)
                    .frame(width: rect.width, height: rect.height)
                    .contentShape(.rect)
                    .offset(x: rect.minX, y: rect.minY)
                    .pointerStyle(.grabIdle)
                    .gesture(moveGesture(size: size))

                ForEach(Handle.allCases, id: \.self) { handle in
                    handleView(handle)
                        .position(x: rect.minX + rect.width * handle.unit.x, y: rect.minY + rect.height * handle.unit.y)
                        .gesture(resizeGesture(handle, size: size))
                }

                Text(Format.resolution(width: Int(crop.width * editor.sourceSize.width), height: Int(crop.height * editor.sourceSize.height)))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: .capsule)
                    .foregroundStyle(.white)
                    .position(x: rect.midX, y: max(12, rect.minY - 14))
                    .allowsHitTesting(false)
            }
        }
    }

    private func thirds(_ rect: CGRect) -> some View {
        Path { p in
            for i in 1...2 {
                let x = rect.minX + rect.width * CGFloat(i) / 3
                let y = rect.minY + rect.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: rect.minY)); p.addLine(to: CGPoint(x: x, y: rect.maxY))
                p.move(to: CGPoint(x: rect.minX, y: y)); p.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
        }
        .stroke(.white.opacity(0.35), lineWidth: 0.5)
        .allowsHitTesting(false)
    }

    private func handleView(_ handle: Handle) -> some View {
        Group {
            if handle.isCorner {
                RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 14, height: 14)
            } else {
                Capsule().fill(.white)
                    .frame(width: handle == .top || handle == .bottom ? 24 : 6,
                           height: handle == .top || handle == .bottom ? 6 : 24)
            }
        }
        .shadow(color: .black.opacity(0.4), radius: 2)
        .frame(width: 28, height: 28)
        .contentShape(.rect)
        .pointerStyle(handle.isCorner ? .frameResize(position: position(handle)) :
            (handle == .top || handle == .bottom ? .rowResize : .columnResize))
    }

    private func position(_ handle: Handle) -> FrameResizePosition {
        switch handle {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        default: .bottomTrailing
        }
    }

    private func moveGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if origin == nil {
                    origin = editor.project.crop
                    editor.beginDrag()
                }
                guard let start = origin else { return }
                var next = start
                next.x = start.x + value.translation.width / size.width
                next.y = start.y + value.translation.height / size.height
                editor.setCrop(next.clamped())
            }
            .onEnded { _ in
                origin = nil
                editor.endDrag()
            }
    }

    private func resizeGesture(_ handle: Handle, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if origin == nil {
                    origin = editor.project.crop
                    editor.beginDrag()
                }
                guard let start = origin else { return }
                let dx = value.translation.width / size.width
                let dy = value.translation.height / size.height
                var left = start.x, right = start.x + start.width
                var top = start.y, bottom = start.y + start.height
                let minSize = 0.05
                if handle.movesLeft { left = min(max(0, left + dx), right - minSize) }
                if handle.movesRight { right = max(min(1, right + dx), left + minSize) }
                if handle.movesTop { top = min(max(0, top + dy), bottom - minSize) }
                if handle.movesBottom { bottom = max(min(1, bottom + dy), top + minSize) }

                var next = CropRect(x: left, y: top, width: right - left, height: bottom - top)
                if let ratio = editor.project.cropAspect.ratio(source: editor.sourceSize) {
                    next = fit(next, ratio: ratio, handle: handle, start: start)
                }
                editor.setCrop(next.clamped())
            }
            .onEnded { _ in
                origin = nil
                editor.endDrag()
            }
    }

    /// Adjusts a resized rect to a pixel aspect `ratio`, keeping the side opposite the dragged
    /// handle fixed and staying inside the frame.
    private func fit(_ r: CropRect, ratio: Double, handle: Handle, start: CropRect) -> CropRect {
        let src = editor.sourceSize
        // Normalized height that pairs with a normalized width for this pixel ratio.
        let hForW = { (w: Double) in w * src.width / (ratio * src.height) }
        let wForH = { (h: Double) in h * ratio * src.height / src.width }

        var w = r.width, h = r.height
        if handle == .top || handle == .bottom {
            w = wForH(h)
        } else {
            h = hForW(w)
        }
        // Shrink to fit inside the frame.
        let maxW = handle.movesLeft ? start.x + start.width : (handle.movesRight ? 1 - start.x : 1)
        let maxH = handle.movesTop ? start.y + start.height : (handle.movesBottom ? 1 - start.y : 1)
        if w > maxW { w = maxW; h = hForW(w) }
        if h > maxH { h = maxH; w = wForH(h) }

        var x = handle.movesLeft ? start.x + start.width - w : start.x
        var y = handle.movesTop ? start.y + start.height - h : start.y
        if handle == .top || handle == .bottom { x = start.x + (start.width - w) / 2 }
        if handle == .left || handle == .right { y = start.y + (start.height - h) / 2 }
        return CropRect(x: x, y: y, width: w, height: h)
    }
}

/// Selection boxes for text overlays visible at the playhead. The text itself is drawn by the
/// compositor, so the box lines up with exactly what will be exported.
struct TextHandlesOverlay: View {
    let editor: EditorModel
    @State private var dragStart: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { editor.selectedTextID = nil }
                ForEach(editor.project.texts.filter { $0.isVisible(atSource: editor.currentSource) }) { text in
                    if let frame = TextRenderer.normalizedFrame(text, canvas: editor.renderSize) {
                        let selected = editor.selectedTextID == text.id
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(selected ? Color.accentColor : .white.opacity(0.6),
                                          style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: selected ? [] : [4, 3]))
                            .contentShape(.rect)
                            .frame(width: frame.width * size.width, height: frame.height * size.height)
                            .offset(x: frame.minX * size.width, y: frame.minY * size.height)
                            .pointerStyle(.grabIdle)
                            .gesture(drag(text, size: size))
                            .onTapGesture { editor.selectedTextID = text.id }
                    }
                }
            }
        }
    }

    private func drag(_ text: TextOverlay, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = text.position
                    editor.selectedTextID = text.id
                    editor.beginDrag()
                }
                guard let start = dragStart else { return }
                let p = CGPoint(x: start.x + value.translation.width / size.width,
                                y: start.y + value.translation.height / size.height)
                editor.updateText(text.id, field: "position") { $0.position = p }
            }
            .onEnded { _ in
                dragStart = nil
                editor.endDrag()
            }
    }
}
