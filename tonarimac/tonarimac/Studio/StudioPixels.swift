import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum StudioImages {
    static let maxSourcePixels = 24_000_000
    static let maxSourceBytes = 96_000_000
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bitmapInfo = CGBitmapInfo(rawValue:
        CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)

    static func read(_ url: URL, id: UUID = UUID()) throws -> StudioSource {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard url.isFileURL, let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let bytes = values.fileSize, bytes > 0 else {
            throw StudioFailure.image
        }
        guard bytes <= maxSourceBytes else { throw StudioFailure.imageLimit }
        return try decode(Data(contentsOf: url), id: id)
    }

    static func decode(_ data: Data, id: UUID) throws -> StudioSource {
        guard data.count <= maxSourceBytes else { throw StudioFailure.imageLimit }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true,
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = (metadata[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue,
              let height = (metadata[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue,
              width > 0, height > 0 else { throw StudioFailure.image }
        guard width <= maxSourcePixels / height else { throw StudioFailure.imageLimit }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw StudioFailure.image }
        return StudioSource(id: id, data: data, image: image)
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw StudioFailure.destination }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw StudioFailure.destination }
    }

    static func pngData(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { throw StudioFailure.image }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw StudioFailure.image }
        return output as Data
    }

    static func context(width: Int, height: Int, data: UnsafeMutableRawPointer? = nil) -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: colorSpace, bitmapInfo: bitmapInfo.rawValue)
    }
}

nonisolated struct StudioRaster {
    let width: Int
    let height: Int
    private(set) var bytes: [UInt8]

    init(image: CGImage) throws {
        let width = image.width, height = image.height
        self.width = width
        self.height = height
        bytes = Array(repeating: 0, count: width * height * 4)
        let drew = bytes.withUnsafeMutableBytes { buffer in
            guard let context = StudioImages.context(width: width, height: height, data: buffer.baseAddress) else {
                return false
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { throw StudioFailure.image }
    }

    func image() throws -> CGImage {
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: StudioImages.colorSpace, bitmapInfo: StudioImages.bitmapInfo,
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw StudioFailure.image }
        return image
    }

    private func perimeter() -> [Int] {
        let columns = 0..<width
        return Array(columns) + columns.map { (height - 1) * width + $0 }
            + (1..<max(1, height - 1)).flatMap { [$0 * width, ($0 + 1) * width - 1] }
    }

    // A predominantly transparent border is already an authored matte.
    // For opaque sheets only remove pixels connected to the outer edge.
    mutating func removeBackground(tolerance: Int) throws {
        typealias RGB = SIMD3<Int>
        let edges = perimeter()
        var palette: [Int: (count: Int, color: RGB)] = [:]
        var transparent = 0
        for point in edges {
            let index = point * 4
            guard bytes[index + 3] >= 240 else {
                if bytes[index + 3] < 20 { transparent += 1 }
                continue
            }
            let color = RGB(Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2]))
            let bucket = (color.x / 16) * 256 + (color.y / 16) * 16 + color.z / 16
            if let entry = palette[bucket] {
                palette[bucket] = (entry.count + 1, entry.color &+ color)
            } else {
                palette[bucket] = (1, color)
            }
        }
        guard transparent * 8 < edges.count else { return }
        let sorted = palette.sorted {
            $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
        }.map(\.value)
        guard let strongest = sorted.first, strongest.count * 10 >= edges.count else { return }
        let key = strongest.color / RGB(repeating: strongest.count)
        var keys = [key]
        if sorted.count > 1, sorted[1].count * 6 >= edges.count {
            let color = sorted[1].color / RGB(repeating: sorted[1].count)
            let neutral = distance(key, RGB(repeating: key.y)) < 12
                && distance(color, RGB(repeating: color.y)) < 12
            if neutral && distance(key, color) <= 65 { keys.append(color) }
        }
        var visited = Array(repeating: false, count: width * height)
        var queue: [Int32] = []
        let tolerance = min(120, max(0, tolerance))

        func visit(_ point: Int) {
            guard !visited[point] else { return }
            visited[point] = true
            let index = point * 4
            let color = RGB(Int(bytes[index]), Int(bytes[index + 1]), Int(bytes[index + 2]))
            guard bytes[index + 3] < 20 || keys.contains(where: { distance(color, $0) <= tolerance }) else { return }
            bytes[index] = 0
            bytes[index + 1] = 0
            bytes[index + 2] = 0
            bytes[index + 3] = 0
            queue.append(Int32(point))
        }
        for edge in edges { visit(edge) }
        var steps = 0
        while let next = queue.popLast() {
            let point = Int(next)
            let x = point % width
            if x > 0 { visit(point - 1) }
            if x + 1 < width { visit(point + 1) }
            if point >= width { visit(point - width) }
            if point + width < width * height { visit(point + width) }
            steps += 1
            if steps % 32768 == 0 { try Task.checkCancellation() }
        }
    }

    func contentBounds(in area: CGRect) -> CGRect? {
        let x0 = Int(area.minX), x1 = Int(area.maxX)
        let y0 = Int(area.minY), y1 = Int(area.maxY)
        var left = x1, right = x0 - 1, top = y1, bottom = y0 - 1
        for y in y0..<y1 {
            for x in x0..<x1 where bytes[(y * width + x) * 4 + 3] > 18 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = y
            }
        }
        guard left <= right else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    func mask(in area: CGRect, maxSide: Int) -> StudioMask {
        let scale = min(1, CGFloat(maxSide) / max(area.width, area.height))
        let maskWidth = max(1, Int((area.width * scale).rounded(.up)))
        let maskHeight = max(1, Int((area.height * scale).rounded(.up)))
        var pixels = Array(repeating: false, count: maskWidth * maskHeight)
        // Sample the block's center and diagonals so small detached marks survive a scaled analysis.
        for y in 0..<maskHeight {
            for x in 0..<maskWidth {
                for point in [0.22, 0.5, 0.78] {
                    let sx = min(Int(area.maxX) - 1, Int(area.minX + (CGFloat(x) + point) * area.width / CGFloat(maskWidth)))
                    let sy = min(Int(area.maxY) - 1, Int(area.minY + (CGFloat(y) + point) * area.height / CGFloat(maskHeight)))
                    if bytes[(sy * width + sx) * 4 + 3] > 22 {
                        pixels[y * maskWidth + x] = true
                        break
                    }
                }
            }
        }
        return StudioMask(width: maskWidth, height: maskHeight, pixels: pixels, source: area)
    }

    private func distance(_ lhs: SIMD3<Int>, _ rhs: SIMD3<Int>) -> Int {
        max(abs(lhs.x - rhs.x), abs(lhs.y - rhs.y), abs(lhs.z - rhs.z))
    }
}

nonisolated struct StudioMask {
    struct Part {
        let area: Int
        let rect: CGRect
    }

    let width: Int
    let height: Int
    let pixels: [Bool]
    let source: CGRect

    func sourceRect(_ rect: CGRect) -> CGRect {
        CGRect(x: source.minX + rect.minX * source.width / CGFloat(width),
               y: source.minY + rect.minY * source.height / CGFloat(height),
               width: rect.width * source.width / CGFloat(width),
               height: rect.height * source.height / CGFloat(height)).integral.intersection(source)
    }

    func components() -> [Part] {
        var unvisited = pixels
        var result: [Part] = []
        var queue: [Int] = []
        for start in unvisited.indices where unvisited[start] {
            queue.append(start)
            unvisited[start] = false
            var area = 0, x0 = width, y0 = height, x1 = 0, y1 = 0
            while let next = queue.popLast() {
                let x = next % width, y = next / width
                x0 = min(x0, x); x1 = max(x1, x)
                y0 = min(y0, y); y1 = max(y1, y)
                area += 1
                for py in max(0, y - 1)...min(height - 1, y + 1) {
                    for px in max(0, x - 1)...min(width - 1, x + 1) {
                        let neighbor = py * width + px
                        if unvisited[neighbor] {
                            unvisited[neighbor] = false
                            queue.append(neighbor)
                        }
                    }
                }
            }
            result.append(Part(area: area, rect: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)))
        }
        return result
    }

    func splitAtValley(_ rect: CGRect) -> [CGRect]? {
        let dimensions = [true, false]
        for horizontal in dimensions {
            let span = Int(horizontal ? rect.width : rect.height)
            guard span >= 18 else { continue }
            let start = Int(horizontal ? rect.minX : rect.minY)
            let cross = horizontal ? Int(rect.minY)..<Int(rect.maxY) : Int(rect.minX)..<Int(rect.maxX)
            let counts = (start..<(start + span)).map { index in
                cross.reduce(0) { count, coordinate in
                    count + (pixels[horizontal ? coordinate * width + index : index * width + coordinate] ? 1 : 0)
                }
            }
            let candidates = (span / 4)..<(span - span / 4)
            guard let valley = candidates.min(by: { counts[$0] < counts[$1] }),
                  let left = counts[..<valley].max(), let right = counts[valley...].max(),
                  min(left, right) > 0, counts[valley] * 8 <= min(left, right) else { continue }
            let split = CGFloat(start + valley)
            return horizontal
                ? [CGRect(x: rect.minX, y: rect.minY, width: split - rect.minX, height: rect.height),
                   CGRect(x: split, y: rect.minY, width: rect.maxX - split, height: rect.height)]
                : [CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: split - rect.minY),
                   CGRect(x: rect.minX, y: split, width: rect.width, height: rect.maxY - split)]
        }
        return nil
    }

    func frames(sourceID: UUID, expected: Int) -> [StudioFrame] {
        let parts = components().sorted {
            if $0.area != $1.area { return $0.area > $1.area }
            if $0.rect.minY != $1.rect.minY { return $0.rect.minY < $1.rect.minY }
            return $0.rect.minX < $1.rect.minX
        }
        guard let largest = parts.first else { return [] }
        let main = parts.filter {
            $0.area * 4 >= largest.area
                && $0.rect.width >= largest.rect.width * 0.24 && $0.rect.height >= largest.rect.height * 0.24
        }
        var bodies = main.map(\.rect)
        for _ in bodies.count..<max(bodies.count, min(expected, 1_024)) {
            let candidates = bodies.indices.sorted { bodies[$0].area > bodies[$1].area }
            guard let candidate = candidates.lazy.compactMap({ index in
                splitAtValley(bodies[index]).map { (index, $0) }
            }).first else { break }
            bodies.replaceSubrange(candidate.0...candidate.0, with: candidate.1)
        }
        var regions = bodies
        for part in parts where !main.contains(where: { $0.rect == part.rect }) {
            guard part.area >= max(3, largest.area / 1_250) else { continue }
            let nearest = bodies.indices.filter { index in
                bodies[index].insetBy(dx: -bodies[index].width * 0.36, dy: -bodies[index].height * 0.24)
                    .intersects(part.rect)
            }.min { lhs, rhs in
                gap(part.rect, bodies[lhs]) < gap(part.rect, bodies[rhs])
            }
            if let nearest { regions[nearest] = regions[nearest].union(part.rect) }
        }
        // Small differences between poses should not change the order within a row.
        var pending = bodies.indices.sorted { bodies[$0].midY < bodies[$1].midY }
        var ordered: [Int] = []
        while let first = pending.first {
            let row = pending.filter { abs(bodies[$0].midY - bodies[first].midY) <= min(bodies[$0].height, bodies[first].height) * 0.45 }
            let used = Set(row)
            ordered.append(contentsOf: row.sorted { bodies[$0].midX < bodies[$1].midX })
            pending.removeAll { used.contains($0) }
        }
        return ordered.map { index in
            let rect = sourceRect(regions[index]).insetBy(dx: -2, dy: -2).intersection(source)
            return StudioFrame(sourceID: sourceID, crop: StudioRect(rect), bodyHint: StudioRect(sourceRect(bodies[index])))
        }
    }

    private func gap(_ effect: CGRect, _ body: CGRect) -> CGFloat {
        let x = max(0, effect.minX - body.maxX, body.minX - effect.maxX)
        let y = max(0, effect.minY - body.maxY, body.minY - effect.maxY)
        return hypot(x, y) + hypot(effect.midX - body.midX, effect.midY - body.midY) * 0.08
    }
}

private extension CGRect {
    nonisolated var area: CGFloat { width * height }
}
