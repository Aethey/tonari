import AppKit
import ImageIO
import Observation
import QuartzCore

/// Room-local permission. A new visit to the Mac always starts indoors.
@MainActor @Observable
final class DesktopOuting: NSObject {
    private(set) var allowed = false
    private(set) var outside = false
    @ObservationIgnored private var dragging = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var inactiveSession = false
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private weak var room: NSPanel?
    @ObservationIgnored private var previousEdge: Edge?

    func toggle(in room: NSPanel) {
        if allowed { reset(); return }
        self.room = room
        allowed = true
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(suspend(_:)), name: event, object: nil)
        }
        for event in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(resumeOutings(_:)), name: event, object: nil)
        }
        restart(soon: true)
    }

    func reset() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        allowed = false
        dragging = false
        sleeping = false
        inactiveSession = false
        restart()
        room = nil
    }

    func setDragging(_ value: Bool) {
        // A scheduled departure during a drag is skipped without reloading frames.
        dragging = value
    }

    @objc private func suspend(_ note: Notification) {
        if note.name == NSWorkspace.screensDidSleepNotification { sleeping = true }
        else { inactiveSession = true }
        restart()
    }

    @objc private func resumeOutings(_ note: Notification) {
        if note.name == NSWorkspace.screensDidWakeNotification { sleeping = false }
        else { inactiveSession = false }
        restart()
    }

    func restart(soon: Bool = false) {
        schedule?.cancel()
        schedule = nil
        comeHome()
        guard allowed, !sleeping, !inactiveSession else { return }
        schedule = Task { [weak self] in
            var delay = soon ? Int.random(in: 2...5) : Int.random(in: 35...95)
            let loader = OutingFrames()
            do {
                // Prepare once per schedule, before the first window is presented.
                let wave = try await loader.decode()
                try Task.checkCancellation()
                guard wave.count == 4 else { self?.reset(); return }
                var walk: [CGImage] = []
                var seated: CGImage?
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    for name in ["tonari-walk-000", "tonari-walk-001", "tonari-walk-002",
                                 "tonari-walk-003", "tonari-sit-003"] {
                        try await Task.sleep(for: .milliseconds(32))
                        guard let source = NSImage(named: name)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                              let frame = await loader.scaled(source) else { continue }
                        if name == "tonari-sit-003" { seated = frame } else { walk.append(frame) }
                    }
                }
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(150))
                    guard let self, !Task.isCancelled else { return }
                    if let duration = self.goOut(wave, walk: walk, seated: seated) {
                        try await Task.sleep(for: .seconds(duration))
                        try Task.checkCancellation()
                        self.comeHome()
                    }
                    delay = Int.random(in: 35...95)
                }
            } catch { return }
        }
    }

    private func comeHome() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        outside = false
    }

    private enum Edge: CaseIterable {
        case left, right, top, bottom
        var horizontal: Bool { self == .top || self == .bottom }
        var rotation: CGFloat {
            switch self {
            case .left: -.pi / 2
            case .right: .pi / 2
            case .top: .pi
            case .bottom: 0
            }
        }

        // Use a short strip along the usable desktop edge. Exclude the room so
        // that its stop button is always reachable, including on small displays.
        func strip(in screen: CGRect, avoiding room: CGRect) -> CGRect? {
            let thickness: CGFloat = 124
            let base = horizontal ? screen.minX : screen.minY
            let end = horizontal ? screen.maxX : screen.maxY
            let low = max(base, (horizontal ? room.minX : room.minY) - 12)
            let high = min(end, (horizontal ? room.maxX : room.maxY) + 12)
            let band: CGRect
            switch self {
            case .bottom: band = CGRect(x: base, y: screen.minY, width: screen.width, height: thickness)
            case .top: band = CGRect(x: base, y: screen.maxY - thickness, width: screen.width, height: thickness)
            case .left: band = CGRect(x: screen.minX, y: base, width: thickness, height: screen.height)
            case .right: band = CGRect(x: screen.maxX - thickness, y: base, width: thickness, height: screen.height)
            }
            let spans = band.intersects(room) ? [(base, low), (high, end)] : [(base, end)]
            guard let (start, finish) = spans.filter({ $0.1 - $0.0 >= 210 }).randomElement() else { return nil }
            let length = min(328, finish - start)
            let offset = CGFloat.random(in: start...max(start, finish - length)).rounded()
            return horizontal
                ? CGRect(x: offset, y: band.minY, width: length, height: thickness)
                : CGRect(x: band.minX, y: offset, width: thickness, height: length)
        }
    }

    private func goOut(_ wave: [CGImage], walk: [CGImage], seated: CGImage?) -> Double? {
        guard allowed, !dragging, !sleeping, let room, let screen = room.screen, wave.count == 4 else { return nil }
        let choices = Edge.allCases.shuffled().compactMap { edge in
            edge.strip(in: screen.visibleFrame, avoiding: room.frame).map { (edge, $0) }
        }
        guard let (edge, frame) = choices.first(where: { $0.0 != previousEdge }) ?? choices.first else { return nil }
        previousEdge = edge
        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        window.contentView = view
        guard let root = view.layer else { return nil }
        root.masksToBounds = true
        let sprite = CALayer()
        sprite.bounds = CGRect(x: 0, y: 0, width: 100, height: 116)
        sprite.contentsGravity = .resizeAspect
        sprite.contentsScale = screen.backingScaleFactor
        let forward = Bool.random()
        let rotation = CATransform3DMakeRotation(edge.rotation, 0, 0, 1)
        sprite.transform = CATransform3DScale(rotation, forward ? -1 : 1, 1, 1)
        root.addSublayer(sprite)

        // Local +Y always points into the desktop, including upside down at the top.
        func point(_ progress: CGFloat, _ depth: CGFloat) -> CGPoint {
            let length = edge.horizontal ? frame.width : frame.height
            let along = 54 + (length - 108) * (forward ? progress : 1 - progress)
            switch edge {
            case .bottom: return CGPoint(x: along, y: depth)
            case .top: return CGPoint(x: length - along, y: frame.height - depth)
            case .left: return CGPoint(x: depth, y: length - along)
            case .right: return CGPoint(x: frame.width - depth, y: along)
            }
        }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = reduced ? 3.0 : Double.random(in: 8...11)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.position = point(0, reduced ? 16 : -64)
        sprite.contents = wave[2]
        if !reduced {
            // Core Animation interpolates the path and swaps only discrete sprite
            // frames. No display link, per-frame timers or window repositioning.
            let path = CAKeyframeAnimation(keyPath: "position")
            let depth: CGFloat = edge == .bottom ? 57 : CGFloat.random(in: 34...52)
            path.values = [point(0, -64), point(0, 7), point(0, 7), point(0, 24),
                           point(0, 24), point(0, depth), point(1, depth), point(1, edge == .bottom ? 56 : 22),
                           point(1, edge == .bottom ? 56 : 22), point(1, -64)].map { NSValue(point: $0) }
            path.keyTimes = [0, 0.08, 0.16, 0.21, 0.40, 0.46, 0.76, 0.81, 0.92, 1]
            path.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 9)
            path.duration = duration
            sprite.add(path, forKey: "outing.path")

            let rest = edge == .bottom ? seated ?? wave[0] : wave[0]
            let poses = CAKeyframeAnimation(keyPath: "contents")
            var frames = [wave[0]]
            var times: [NSNumber] = [0]
            let greeting = Bool.random() ? [1, 2, 3, 2, 1, 2, 3, 0] : [1, 2, 3, 2, 0]
            for (i, index) in greeting.enumerated() {
                frames.append(wave[index])
                times.append(NSNumber(value: 0.18 + Double(i) * 0.24 / Double(greeting.count)))
            }
            if walk.count == 4 {
                for i in 0..<12 {
                    frames.append(walk[i % 4])
                    times.append(NSNumber(value: 0.44 + Double(i) * 0.027))
                }
            }
            frames += [rest, wave[1], wave[0]]
            times += [0.77, 0.89, 0.96]
            poses.values = frames
            poses.keyTimes = times
            poses.calculationMode = .discrete
            poses.duration = duration
            sprite.add(poses, forKey: "outing.poses")
        }
        CATransaction.commit()
        panel = window
        outside = true
        window.orderFrontRegardless()
        return duration
    }
}

private actor OutingFrames {
    func scaled(_ source: CGImage) -> CGImage? {
        let scale = min(1, 256.0 / Double(max(source.width, source.height)))
        let width = max(1, Int(Double(source.width) * scale))
        let height = max(1, Int(Double(source.height) * scale))
        guard !Task.isCancelled,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    func decode() throws -> [CGImage] {
        var result: [CGImage] = []
        for i in 0..<4 {
            try Task.checkCancellation()
            guard let url = Bundle.main.url(forResource: "outing-wave-\(i)", withExtension: "png"),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 256,
                    kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { return [] }
            result.append(image)
        }
        return result
    }
}
