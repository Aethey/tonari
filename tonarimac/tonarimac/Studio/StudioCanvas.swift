import CoreGraphics
import SwiftUI

struct StudioCheckerboard: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.125)))
            let cell = max(14, size.width / 140, size.height / 140)
            var pattern = Path()
            for row in 0..<Int(ceil(size.height / cell)) {
                for column in stride(from: row % 2, to: Int(ceil(size.width / cell)), by: 2) {
                    pattern.addRect(CGRect(x: Double(column) * cell, y: Double(row) * cell, width: cell, height: cell))
                }
            }
            context.fill(pattern, with: .color(Color(white: 0.17)))
        }
        .accessibilityHidden(true)
    }
}

struct StudioSheetCanvas: View {
    private enum Operation {
        case move(StudioFrame)
        case resize(StudioFrame, leading: Bool, top: Bool)
        case draw
    }

    let editor: StudioEditor
    let source: StudioSource
    let accent: Color
    let zoom: CGFloat?
    @State private var operation: Operation?
    @State private var newRect: CGRect?

    var body: some View {
        GeometryReader { geometry in
            let fit = min(max(1, geometry.size.width - 28) / source.bounds.width,
                          max(1, geometry.size.height - 28) / source.bounds.height)
            let ratio = zoom.map { min($0, 64_000 / max(source.bounds.width, source.bounds.height)) } ?? fit
            let imageSize = CGSize(width: source.bounds.width * ratio, height: source.bounds.height * ratio)
            let surface = CGSize(width: max(geometry.size.width, imageSize.width + 28),
                                 height: max(geometry.size.height, imageSize.height + 28))
            if zoom != nil {
                ScrollView([.horizontal, .vertical]) {
                    drawing(surface: surface, image: imageSize, scale: ratio)
                }
            } else {
                drawing(surface: geometry.size, image: imageSize, scale: ratio)
            }
        }
        .onChange(of: zoom) { _, _ in
            operation = nil
            newRect = nil
            editor.cancelCrop()
        }
        .onDisappear { editor.cancelCrop() }
    }

    private func drawing(surface: CGSize, image: CGSize, scale: CGFloat) -> some View {
        let stage = CGRect(x: (surface.width - image.width) / 2, y: (surface.height - image.height) / 2,
                           width: image.width, height: image.height)
        return ZStack(alignment: .topLeading) {
            ZStack {
                StudioCheckerboard()
                Image(decorative: source.image, scale: 1).resizable().interpolation(.none)
            }
            .frame(width: stage.width, height: stage.height)
            .position(x: stage.midX, y: stage.midY)
            .allowsHitTesting(false)
            ForEach(Array(editor.document.frames.enumerated()), id: \.element.id) { index, frame in
                if frame.sourceID == source.id {
                    let crop = display(editor.visibleCrop(frame).cgRect, at: stage, scale: scale)
                    cropBox(crop, index: index + 1, selected: editor.selectedID == frame.id)
                        .allowsHitTesting(false)
                }
            }
            if let newRect {
                let crop = display(newRect, at: stage, scale: scale)
                Rectangle().strokeBorder(accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: crop.width, height: crop.height)
                    .position(x: crop.midX, y: crop.midY)
            }
        }
        .frame(width: surface.width, height: surface.height)
        .contentShape(Rectangle())
        .gesture(drag(stage: stage, scale: scale))
    }

    private func cropBox(_ rect: CGRect, index: Int, selected: Bool) -> some View {
        let stroke = selected ? accent : Color(red: 0.51, green: 0.87, blue: 0.78)
        return ZStack(alignment: .topLeading) {
            Rectangle().strokeBorder(stroke, lineWidth: selected ? 2 : 1)
            Text(index, format: .number).font(.system(.caption2, design: .monospaced).bold())
                .padding(.horizontal, 4).padding(.vertical, 2)
                .foregroundStyle(.black)
                .background(stroke, in: UnevenRoundedRectangle(bottomTrailingRadius: 3))
            if selected {
                ForEach(0..<4) { corner in
                    Rectangle().fill(stroke)
                        .frame(width: 7, height: 7)
                        .position(x: corner.isMultiple(of: 2) ? 0 : rect.width, y: corner < 2 ? 0 : rect.height)
                }
            }
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }

    private func drag(stage: CGRect, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if operation == nil { operation = begin(at: value.startLocation, stage: stage, scale: scale) }
                guard let operation else { return }
                let rect = transformed(operation, value: value, stage: stage, scale: scale)
                switch operation {
                case .draw: newRect = rect
                case let .move(frame), let .resize(frame, _, _):
                    editor.updateCrop(StudioRect(rect), id: frame.id)
                }
            }
            .onEnded { value in
                defer { operation = nil; newRect = nil }
                guard let operation else { return }
                let rect = transformed(operation, value: value, stage: stage, scale: scale)
                switch operation {
                case .draw:
                    if rect.width * scale >= 4 && rect.height * scale >= 4 { editor.addFrame(in: source, rect: rect) }
                case let .move(frame), let .resize(frame, _, _):
                    editor.commitCrop(StudioRect(rect), id: frame.id)
                }
            }
    }

    private func begin(at point: CGPoint, stage: CGRect, scale: CGFloat) -> Operation? {
        if let frame = editor.selectedFrame, frame.sourceID == source.id {
            let rect = display(frame.crop.cgRect, at: stage, scale: scale)
            for isLeft in [true, false] {
                for isTop in [true, false] {
                    let x = isLeft ? rect.minX : rect.maxX
                    let y = isTop ? rect.minY : rect.maxY
                    if hypot(x - point.x, y - point.y) <= 11 {
                        return .resize(frame, leading: isLeft, top: isTop)
                    }
                }
            }
        }
        let frames = editor.document.frames.filter { $0.sourceID == source.id }
        if let frame = frames.reversed().first(where: { display($0.crop.cgRect, at: stage, scale: scale).contains(point) }) {
            editor.select(frame.id)
            return .move(frame)
        }
        return editor.document.mode == .manual && stage.contains(point) ? .draw : nil
    }

    private func transformed(_ operation: Operation, value: DragGesture.Value, stage: CGRect, scale: CGFloat) -> CGRect {
        let bounds = source.bounds
        let dx = (value.translation.width / scale).rounded()
        let dy = (value.translation.height / scale).rounded()
        switch operation {
        case .move(let frame):
            let base = frame.crop.cgRect
            return CGRect(x: min(bounds.width - base.width, max(0, base.minX + dx)),
                          y: min(bounds.height - base.height, max(0, base.minY + dy)),
                          width: base.width, height: base.height)
        case .resize(let frame, let leading, let top):
            let base = frame.crop.cgRect
            let left = leading ? max(0, min(base.maxX - 1, base.minX + dx)) : base.minX
            let right = leading ? base.maxX : min(bounds.width, max(left + 1, base.maxX + dx))
            let upper = top ? max(0, min(base.maxY - 1, base.minY + dy)) : base.minY
            let lower = top ? base.maxY : min(bounds.height, max(upper + 1, base.maxY + dy))
            return CGRect(x: left, y: upper, width: right - left, height: lower - upper)
        case .draw:
            let a = pixel(value.startLocation, stage: stage, scale: scale)
            let b = pixel(value.location, stage: stage, scale: scale)
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
    }

    private func pixel(_ point: CGPoint, stage: CGRect, scale: CGFloat) -> CGPoint {
        CGPoint(x: min(source.bounds.width, max(0, ((point.x - stage.minX) / scale).rounded())),
                y: min(source.bounds.height, max(0, ((point.y - stage.minY) / scale).rounded())))
    }

    private func display(_ rect: CGRect, at stage: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: stage.minX + rect.minX * scale, y: stage.minY + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }
}
