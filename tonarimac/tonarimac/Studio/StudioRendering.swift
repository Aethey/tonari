import CoreGraphics
import Foundation

nonisolated struct StudioPreview: Sendable {
    let frames: [UUID: CGImage]
    let canvas: CGSize
}

actor StudioRenderer {
    private struct Prepared {
        let raster: StudioRaster
        let image: CGImage
    }

    private struct CacheKey: Hashable {
        let id: UUID
        let tolerance: Int?
    }

    private struct Placement {
        let frame: StudioFrame
        let crop: CGRect
        let rect: CGRect
    }

    private struct Layout {
        let canvas: CGSize
        let anchor: CGPoint
        let frames: [Placement]
    }

    private var prepared: [CacheKey: Prepared] = [:]
    private var cacheOrder: [CacheKey] = []

    func discardCache() {
        prepared.removeAll()
        cacheOrder.removeAll()
    }

    func read(_ url: URL) throws -> StudioSource { try StudioImages.read(url) }

    func encodeSource(_ image: CGImage) throws -> StudioSource {
        StudioSource(id: UUID(), data: try StudioImages.pngData(image), image: image)
    }

    func slice(_ sheet: StudioSource, document: StudioDocument) throws -> [StudioFrame] {
        switch document.mode {
        case .manual:
            return document.frames
        case .grid:
            let columns = min(sheet.image.width, max(1, document.columns))
            let rows = min(sheet.image.height, max(1, document.rows))
            // A grid's cardinality is bounded by useful source pixels, with a ceiling for
            // degenerate dense grids. Automatic and hand-edited sequences are independent.
            guard columns * rows <= 16_384 else { throw StudioFailure.canvasLimit }
            return (0..<rows).flatMap { row in
                (0..<columns).map { column in
                    let x = sheet.image.width * column / columns
                    let y = sheet.image.height * row / rows
                    let right = sheet.image.width * (column + 1) / columns
                    let bottom = sheet.image.height * (row + 1) / rows
                    return StudioFrame(sourceID: sheet.id, crop: StudioRect(x: x, y: y, width: right - x, height: bottom - y))
                }
            }
        case .auto:
            let image = try prepare(sheet, tolerance: document.processing.tolerance)
            let frames = image.raster.mask(in: sheet.bounds, maxSide: 760).frames(sourceID: sheet.id, expected: document.expected)
            guard !frames.isEmpty else { throw StudioFailure.noForeground }
            return frames
        }
    }

    func preview(_ document: StudioDocument, sources: [UUID: StudioSource]) throws -> StudioPreview {
        let layout = try layout(document, sources: sources)
        let pixels = layout.canvas.width * layout.canvas.height * CGFloat(layout.frames.count)
        let scale = min(1, 400 / max(layout.canvas.width, layout.canvas.height), sqrt(7_000_000 / max(1, pixels)))
        let size = CGSize(width: max(1, (layout.canvas.width * scale).rounded(.up)),
                          height: max(1, (layout.canvas.height * scale).rounded(.up)))
        var frames: [UUID: CGImage] = [:]
        for placement in layout.frames {
            try Task.checkCancellation()
            frames[placement.frame.id] = try render(placement, in: size, scale: scale,
                                                    settings: document.processing, sources: sources)
        }
        return StudioPreview(frames: frames, canvas: layout.canvas)
    }

    func writeFrames(_ document: StudioDocument, sources: [UUID: StudioSource], to directory: URL,
                     applyPlaybackToPNGs: Bool = false) throws -> StudioManifest {
        let layout = try layout(document, sources: sources)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let frames = applyPlaybackToPNGs && document.reverse ? Array(layout.frames.reversed()) : layout.frames
        let mirror = applyPlaybackToPNGs && document.mirror
        for (index, placement) in frames.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let image = try render(placement, in: layout.canvas, scale: 1,
                                       settings: document.processing, sources: sources,
                                       mirror: mirror)
                try StudioImages.writePNG(image, to: directory.appending(path: StudioManifest.filename(index)))
            }
        }
        var output = document
        var anchor = layout.anchor
        if applyPlaybackToPNGs {
            output.frames = frames.map(\.frame)
            output.reverse = false
            output.mirror = false
            if mirror { anchor.x = layout.canvas.width - anchor.x }
        }
        return StudioManifest(document: output, canvas: layout.canvas, anchor: anchor)
    }

    private func prepare(_ source: StudioSource, tolerance: Int?) throws -> Prepared {
        let key = CacheKey(id: source.id, tolerance: tolerance)
        if let existing = prepared[key] {
            cacheOrder.removeAll { $0 == key }
            cacheOrder.append(key)
            return existing
        }
        try Task.checkCancellation()
        var raster = try StudioRaster(image: source.image)
        if let tolerance { try raster.removeBackground(tolerance: tolerance) }
        let entry = Prepared(raster: raster, image: tolerance == nil ? source.image : try raster.image())
        let cost = raster.bytes.count * (tolerance == nil ? 1 : 2)
        var currentCost = prepared.reduce(0) { sum, item in
            sum + item.value.raster.bytes.count * (item.key.tolerance == nil ? 1 : 2)
        }
        while let oldest = cacheOrder.first, cacheOrder.count >= 5 || currentCost + cost > 90_000_000 {
            cacheOrder.removeFirst()
            if let existing = prepared.removeValue(forKey: oldest) {
                currentCost -= existing.raster.bytes.count * (oldest.tolerance == nil ? 1 : 2)
            }
        }
        prepared[key] = entry
        cacheOrder.append(key)
        return entry
    }

    private func layout(_ document: StudioDocument, sources: [UUID: StudioSource]) throws -> Layout {
        guard !document.frames.isEmpty else { throw StudioFailure.noFrames }
        let settings = document.processing
        let scale = min(4, max(0.1, settings.scale))
        let reference = settings.alignment == .preserveCanvas
            ? CGSize(width: document.frames.map(\.crop.width).max() ?? 0,
                     height: document.frames.map(\.crop.height).max() ?? 0)
            : .zero
        var union = CGRect.null
        var placements: [Placement] = []
        for frame in document.frames {
            try Task.checkCancellation()
            guard let source = sources[frame.sourceID] else { throw StudioFailure.library }
            let crop = frame.crop.cgRect.intersection(source.bounds)
            guard !crop.isNull, !crop.isEmpty else { throw StudioFailure.library }
            let content: CGRect
            let body: CGRect
            if settings.alignment == .preserveCanvas && !settings.trim {
                content = crop
                body = crop
            } else {
                let image = try prepare(source, tolerance: settings.removeBackground ? settings.tolerance : nil)
                content = image.raster.contentBounds(in: crop) ?? crop
                if settings.alignment == .preserveCanvas {
                    body = content
                } else if let hint = frame.bodyHint?.cgRect.intersection(content), !hint.isEmpty, !hint.isNull {
                    body = image.raster.contentBounds(in: hint) ?? hint
                } else {
                    let mask = image.raster.mask(in: content, maxSide: 96)
                    body = mask.components().max(by: { $0.area < $1.area }).map { mask.sourceRect($0.rect) } ?? content
                }
            }
            let visible = settings.trim ? content : crop
            let anchor: CGPoint
            switch settings.alignment {
            case .bottom:
                anchor = CGPoint(x: body.midX, y: body.maxY)
            case .center:
                anchor = CGPoint(x: body.midX, y: body.midY)
            case .preserveCanvas:
                anchor = CGPoint(x: crop.minX + reference.width / 2, y: crop.minY + reference.height)
            case .custom:
                anchor = CGPoint(x: body.minX + body.width * settings.anchorX, y: body.minY + body.height * settings.anchorY)
            }
            let rect = CGRect(x: ((visible.minX - anchor.x) * scale).rounded() + CGFloat(frame.offsetX),
                              y: ((visible.minY - anchor.y) * scale).rounded() + CGFloat(frame.offsetY),
                              width: max(1, (visible.width * scale).rounded()),
                              height: max(1, (visible.height * scale).rounded()))
            union = union.union(rect)
            placements.append(Placement(frame: frame, crop: visible, rect: rect))
        }
        let padding = CGFloat(max(0, settings.padding))
        let left = min(0, union.minX), top = min(0, union.minY)
        let box = CGRect(x: left, y: top, width: max(0, union.maxX) - left,
                         height: max(0, union.maxY) - top)
            .insetBy(dx: -padding, dy: -padding).integral
        guard box.width <= 8_192, box.height <= 8_192, box.width * box.height <= 24_000_000 else {
            throw StudioFailure.canvasLimit
        }
        let canvas = box.size
        let anchor = CGPoint(x: -box.minX, y: -box.minY)
        return Layout(canvas: canvas, anchor: anchor, frames: placements.map {
            Placement(frame: $0.frame, crop: $0.crop, rect: $0.rect.offsetBy(dx: anchor.x, dy: anchor.y))
        })
    }

    private func render(_ placement: Placement, in canvas: CGSize, scale: CGFloat, settings: StudioProcessing,
                        sources: [UUID: StudioSource], mirror: Bool = false) throws -> CGImage {
        guard let source = sources[placement.frame.sourceID],
              let context = StudioImages.context(width: Int(canvas.width), height: Int(canvas.height)) else {
            throw StudioFailure.canvasLimit
        }
        let image = settings.removeBackground ? try prepare(source, tolerance: settings.tolerance).image : source.image
        guard let cropped = image.cropping(to: placement.crop) else { throw StudioFailure.image }
        let rect = placement.rect
        // Our recipe uses top-left pixels; the bitmap drawing coordinates start at the bottom.
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        if mirror {
            context.translateBy(x: canvas.width, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.draw(cropped, in: CGRect(x: rect.minX * scale, y: canvas.height - rect.maxY * scale,
                                         width: rect.width * scale, height: rect.height * scale))
        guard let result = context.makeImage() else { throw StudioFailure.image }
        return result
    }
}
