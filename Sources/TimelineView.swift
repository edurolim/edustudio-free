import AppKit
import SwiftUI

private let clipColor = Theme.color(0x2A2D35)

/// Grey clips with scissor marks at the cuts, orange zoom blocks, the orange playhead
/// and a grey "ghost" playhead that follows the mouse.
struct TimelineView: View {
    @ObservedObject var model: EditorModel
    /// Values captured when a zoom drag starts.
    @State private var origin: (start: Double, end: Double)?
    /// A clip being trimmed. Committed on release, because it rebuilds the player.
    @State private var draft: (index: Int, clip: Clip)?

    private enum Part { case body, leading, trailing }

    private let clipY: CGFloat = 34
    private let clipHeight: CGFloat = 44
    private let zoomY: CGFloat = 86
    private let zoomHeight: CGFloat = 40

    var body: some View {
        GeometryReader { geo in
            let total = max(model.project.outputDuration, 0.1)
            let scale = geo.size.width / CGFloat(total)
            let clips = model.project.segments
            ZStack(alignment: .topLeading) {
                ruler(width: geo.size.width, duration: total)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline")).onChanged { g in
                        model.blur()
                        model.seek(Double(g.location.x / scale))
                    })

                ForEach(Array(clips.enumerated()), id: \.offset) { i, clip in
                    clipBlock(i, clip, scale: scale)
                }

                ForEach(model.project.zooms) { zoom in
                    let from = model.project.outputTime(zoom.start)
                    let to = model.project.outputTime(zoom.end)
                    // A zoom inside a removed part has no length left.
                    if to - from > 0.05 {
                        zoomBlock(zoom, width: max(18, CGFloat(to - from) * scale), scale: scale)
                            .offset(x: CGFloat(from) * scale, y: zoomY)
                    }
                }

                if let hover = model.hover {
                    pin(color: model.isCutting ? .white : Color(white: 0.42), scissors: model.isCutting,
                        height: geo.size.height)
                        .offset(x: CGFloat(hover) * scale - 9)
                }
                pin(color: Theme.accent, scissors: false, height: geo.size.height)
                    .offset(x: CGFloat(model.current) * scale - 9)

                ForEach(cutMarks(clips), id: \.id) { mark in
                    scissorsMark(mark)
                        .offset(x: CGFloat(mark.position) * scale - 11, y: clipY - 20)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .coordinateSpace(name: "timeline")
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): model.hover(at: Double(point.x / scale))
                case .ended: model.hover(at: nil)
                }
            }
        }
        .padding(.horizontal, 12)
    }

    // MARK: Playhead

    private func pin(color: Color, scissors: Bool, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack {
                PinHead().fill(color)
                if scissors {
                    Image(systemName: "scissors").font(.system(size: 9, weight: .bold))
                        .foregroundColor(.black).offset(y: -2)
                }
            }
            .frame(width: 18, height: 22)
            Rectangle().fill(color).frame(width: 2, height: max(0, height - 22))
        }
        .frame(width: 18)
        .shadow(color: .black.opacity(0.8), radius: 1)
        .allowsHitTesting(false)
    }

    // MARK: Clips

    private func clipBlock(_ index: Int, _ clip: Clip, scale: CGFloat) -> some View {
        let selected = model.selectedClip == index
        let shown = draft?.index == index ? draft!.clip : clip
        let x = CGFloat(model.project.outputTime(clip.start) + (shown.start - clip.start)) * scale
        let width = max(4, CGFloat(shown.length) * scale - 2)
        return RoundedRectangle(cornerRadius: 9)
            .fill(clipColor)
            .overlay(
                HStack(spacing: 5) {
                    Image(systemName: "film").font(.caption2)
                    Text(length(shown.length)).font(.caption)
                }
                .foregroundColor(.white.opacity(selected ? 1 : 0.75))
                .lineLimit(1)
                .opacity(width > 52 ? 1 : 0)
            )
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(Color.white.opacity(selected ? 1 : 0.12), lineWidth: selected ? 2 : 1))
            .frame(width: width, height: clipHeight)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
                .onChanged { g in
                    model.blur()
                    guard !cutting else { return }
                    model.selectedZoom = nil
                    model.selectedClip = index
                    model.seek(Double(g.location.x / scale))
                }
                .onEnded { g in
                    if cutting { model.cut(at: Double(g.location.x / scale)) }
                })
            .overlay(alignment: .leading) {
                if selected || index == 0 { trimHandle(index, clip, .leading, scale: scale) }
            }
            .overlay(alignment: .trailing) {
                if selected || index == model.project.segments.count - 1 {
                    trimHandle(index, clip, .trailing, scale: scale)
                }
            }
            .offset(x: x, y: clipY)
    }

    /// Option held, or the scissors button on.
    private var cutting: Bool {
        model.cutMode || NSEvent.modifierFlags.contains(.option)
    }

    private func trimHandle(_ index: Int, _ clip: Clip, _ part: Part, scale: CGFloat) -> some View {
        Color.white.opacity(0.001)
            .frame(width: 10, height: clipHeight)
            .overlay(Capsule().fill(Color.white.opacity(0.9)).frame(width: 3, height: 22))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("timeline"))
                .onChanged { g in
                    let clips = model.project.segments
                    let delta = Double(g.translation.width / scale)
                    var changed = clip
                    if part == .leading {
                        let floor = index > 0 ? clips[index - 1].end : 0
                        changed.start = min(max(floor, clip.start + delta), clip.end - 0.2)
                    } else {
                        let ceiling = index + 1 < clips.count ? clips[index + 1].start : model.project.duration
                        changed.end = max(min(ceiling, clip.end + delta), clip.start + 0.2)
                    }
                    draft = (index, changed)
                }
                .onEnded { _ in
                    if let draft = draft { model.setClip(draft.index, draft.clip) }
                    draft = nil
                })
    }

    private struct CutMark {
        var id: Int
        var position: Double
        /// Clip before the cut; -1 means the removed start, `count - 1` the removed end.
        var after: Int
    }

    private func cutMarks(_ clips: [Clip]) -> [CutMark] {
        var marks: [CutMark] = []
        if let first = clips.first, first.start > 0.05 { marks.append(CutMark(id: -1, position: 0, after: -1)) }
        var passed = 0.0
        for (i, clip) in clips.enumerated() {
            passed += clip.length
            if i < clips.count - 1 || model.project.duration - clip.end > 0.05 {
                marks.append(CutMark(id: i, position: passed, after: i))
            }
        }
        return marks
    }

    private func scissorsMark(_ mark: CutMark) -> some View {
        Button {
            let clips = model.project.segments
            if mark.after < 0 {
                model.setClip(0, Clip(start: 0, end: clips[0].end))
            } else if mark.after == clips.count - 1 {
                model.setClip(mark.after, Clip(start: clips[mark.after].start, end: model.project.duration))
            } else {
                model.joinCut(after: mark.after)
            }
        } label: {
            ZStack {
                PinHead().fill(Color.white)
                Image(systemName: "scissors").font(.system(size: 10, weight: .bold)).foregroundColor(.black).offset(y: -2)
            }
            .frame(width: 22, height: 26)
        }
        .buttonStyle(.plain)
        .help("Desfazer este corte")
    }

    // MARK: Zooms

    private func zoomBlock(_ zoom: Zoom, width: CGFloat, scale: CGFloat) -> some View {
        let selected = model.selectedZoom == zoom.id
        return RoundedRectangle(cornerRadius: 9)
            .fill(Theme.accent.opacity(selected ? 1 : 0.82))
            .overlay(
                HStack(spacing: 5) {
                    Image(systemName: "plus.magnifyingglass").font(.caption)
                    Text("\(String(format: "%.1f", zoom.level))×").font(.caption.weight(.semibold))
                    if width > 110 {
                        Image(systemName: zoom.mode == .auto ? "cursorarrow.motionlines" : "scope").font(.caption)
                    }
                }
                .foregroundColor(.white)
                .lineLimit(1)
                .opacity(width > 52 ? 1 : 0)
            )
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white, lineWidth: selected ? 2 : 0))
            .frame(width: width, height: zoomHeight)
            .gesture(drag(zoom, .body, scale: scale))
            .overlay(alignment: .leading) { edge.gesture(drag(zoom, .leading, scale: scale)) }
            .overlay(alignment: .trailing) { edge.gesture(drag(zoom, .trailing, scale: scale)) }
    }

    private var edge: some View {
        Color.white.opacity(0.001)
            .frame(width: 8, height: zoomHeight)
            .overlay(Capsule().fill(Color.white.opacity(0.7)).frame(width: 2, height: 18))
    }

    private func drag(_ zoom: Zoom, _ part: Part, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
            .onChanged { g in
                model.blur()
                model.selectedClip = nil
                model.selectedZoom = zoom.id
                guard let index = model.project.zooms.firstIndex(where: { $0.id == zoom.id }),
                      abs(g.translation.width) > 2 || origin != nil else { return }
                let initial = origin ?? (model.project.zooms[index].start, model.project.zooms[index].end)
                origin = initial
                let delta = Double(g.translation.width / scale)
                // Blocks cannot overlap their neighbours.
                let others = model.project.zooms.filter { $0.id != zoom.id }
                let floor = others.filter { $0.end <= initial.start + 0.001 }.map(\.end).max() ?? 0
                let ceiling = others.filter { $0.start >= initial.end - 0.001 }.map(\.start).min() ?? model.project.duration
                var updated = model.project.zooms[index]
                switch part {
                case .body:
                    let length = initial.end - initial.start
                    updated.start = min(max(initial.start + delta, floor), ceiling - length)
                    updated.end = updated.start + length
                case .leading:
                    updated.start = min(max(initial.start + delta, floor), initial.end - 0.4)
                case .trailing:
                    updated.end = max(min(initial.end + delta, ceiling), initial.start + 0.4)
                }
                model.project.zooms[index] = updated
            }
            .onEnded { _ in origin = nil }
    }

    // MARK: Ruler

    private func ruler(width: CGFloat, duration: Double) -> some View {
        let step = [1.0, 2, 5, 10, 30, 60, 120, 300].first { duration / $0 <= 12 } ?? 600
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(width: width, height: clipY - 2)
            ForEach(Array(stride(from: 0.0, to: duration, by: step)), id: \.self) { t in
                Text(String(format: "%d:%02d", Int(t) / 60, Int(t) % 60))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .offset(x: CGFloat(t / duration) * width + 3)
            }
        }
    }

    private func length(_ seconds: Double) -> String {
        if seconds < 10 { return String(format: "%.1fs", seconds) }
        let s = Int(seconds.rounded())
        return s < 60 ? "\(s)s" : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Round top with a small point at the bottom.
private struct PinHead: Shape {
    func path(in rect: CGRect) -> Path {
        let r = rect.width / 2
        let center = CGPoint(x: rect.midX, y: rect.minY + r)
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: center.x - r * 0.75, y: center.y + r * 0.66))
        path.addArc(center: center, radius: r, startAngle: .degrees(139), endAngle: .degrees(41), clockwise: false)
        path.closeSubpath()
        return path
    }
}
