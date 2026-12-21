import AppKit
import SwiftUI

/// A non-activating room with independent window placement and phone direction.
@MainActor
final class DesktopRoom: NSObject {
    private static let size = CGSize(width: 256, height: 168)
    private static let headerHeight: CGFloat = 32
    private static let snapDistance: CGFloat = 24
    private static let positionKey = "desktopRoomWindowOrigin"
    private var panel: NSPanel?
    private var left = true
    private var moving = false
    private var savedOrigin: CGPoint? = {
        guard let values = UserDefaults.standard.array(forKey: DesktopRoom.positionKey) as? [Double],
              values.count == 2, values.allSatisfy(\.isFinite) else { return nil }
        return CGPoint(x: values[0], y: values[1])
    }()
    private let outing = DesktopOuting()

    func update(model: CompanionModel, enabled: Bool, phoneOnLeft: Bool, occupied: Bool,
                connected: Bool, sendHome: @escaping () -> Void) {
        if !occupied || !enabled { outing.reset() }
        guard enabled else {
            NotificationCenter.default.removeObserver(self)
            moving = false
            panel?.close()
            panel = nil
            return
        }
        let sideChanged = left != phoneOnLeft
        left = phoneOnLeft
        let scene = DesktopScene(model: model, left: left, occupied: occupied,
                                 connected: connected, outing: outing, toggleOuting: { [weak self] in
            guard let self, let panel = self.panel, model.crossing.occupied else { return }
            self.outing.toggle(in: panel)
        }, sendHome: sendHome)
        if let host = panel?.contentView as? RoomHost {
            host.rootView = scene
            if sideChanged, savedOrigin == nil, !moving { position() }
        } else {
            let window = RoomPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                                   styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.hidesOnDeactivate = false
            window.isMovable = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.contentView = RoomHost(rootView: scene)
            window.ignoresMouseEvents = false
            window.onDragStart = { [weak self] in
                self?.moving = true
                self?.outing.setDragging(true)
            }
            window.onDragEnd = { [weak self] pointer in self?.finishMove(at: pointer) }
            panel = window
            position()
            NotificationCenter.default.addObserver(self, selector: #selector(screenChanged(_:)),
                name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
        panel?.orderFrontRegardless()
    }

    @objc private func screenChanged(_ notification: Notification) {
        if !moving { position() }
        outing.restart()
    }

    private func position() {
        guard let panel, let primary = NSScreen.screens.first else { return }
        if let savedOrigin {
            let center = CGPoint(x: savedOrigin.x + panel.frame.width / 2, y: savedOrigin.y + panel.frame.height / 2)
            let screen = Self.screen(containing: center) ?? primary
            panel.setFrameOrigin(Self.placedOrigin(savedOrigin, size: panel.frame.size, in: screen.visibleFrame, snap: false))
        } else {
            let frame = primary.visibleFrame
            let origin = CGPoint(x: left ? frame.minX : frame.maxX - panel.frame.width, y: frame.minY)
            panel.setFrameOrigin(Self.placedOrigin(origin, size: panel.frame.size, in: frame, snap: false))
        }
    }

    private func finishMove(at pointer: CGPoint?) {
        guard moving else { return }
        moving = false
        outing.setDragging(false)
        guard let pointer else {
            position()
            return
        }
        guard let panel,
              let screen = Self.screen(containing: pointer) ?? panel.screen ?? NSScreen.screens.first else { return }
        let origin = Self.placedOrigin(panel.frame.origin, size: panel.frame.size, in: screen.visibleFrame, snap: true)
        panel.setFrameOrigin(origin)
        savedOrigin = origin
        UserDefaults.standard.set([Double(origin.x), Double(origin.y)], forKey: Self.positionKey)
        if outing.outside { outing.restart() }
    }

    private static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    private static func placedOrigin(_ origin: CGPoint, size: CGSize, in frame: CGRect, snap: Bool) -> CGPoint {
        func align(_ position: CGFloat, from lower: CGFloat, to upper: CGFloat) -> CGFloat {
            let upper = max(lower, upper)
            let bounded = min(max(position, lower), upper)
            guard snap else { return bounded }
            let edge = bounded - lower <= upper - bounded ? lower : upper
            return abs(bounded - edge) <= snapDistance ? edge : bounded
        }
        return CGPoint(x: align(origin.x, from: frame.minX, to: frame.maxX - size.width),
                       y: align(origin.y, from: frame.minY, to: frame.maxY - size.height))
    }

    private final class RoomHost: NSHostingView<DesktopScene> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            let y = isFlipped ? bounds.minY : bounds.maxY - DesktopRoom.headerHeight
            addCursorRect(CGRect(x: bounds.minX, y: y, width: bounds.width, height: DesktopRoom.headerHeight),
                          cursor: .openHand)
        }
    }

    private final class RoomPanel: NSPanel {
        var onDragStart: (() -> Void)?
        var onDragEnd: ((CGPoint?) -> Void)?
        private var dragStart: (pointer: CGPoint, origin: CGPoint)?
        private var dragging = false

        override func sendEvent(_ event: NSEvent) {
            // Handle the header before AppKit routes the event into the hosting view.
            switch event.type {
            case .leftMouseDown:
                finishDrag(at: nil)
                let location = event.locationInWindow
                let header = CGRect(x: 0, y: frame.height - DesktopRoom.headerHeight,
                                    width: frame.width, height: DesktopRoom.headerHeight)
                if header.contains(location) {
                    dragStart = (convertPoint(toScreen: location), frame.origin)
                    return
                }
            case .leftMouseDragged where dragStart != nil:
                drag(to: NSEvent.mouseLocation)
                return
            case .leftMouseUp where dragStart != nil:
                let pointer = NSEvent.mouseLocation
                drag(to: pointer)
                finishDrag(at: pointer)
                return
            default:
                break
            }
            super.sendEvent(event)
        }

        private func drag(to pointer: CGPoint) {
            guard let dragStart else { return }
            let dx = pointer.x - dragStart.pointer.x
            let dy = pointer.y - dragStart.pointer.y
            if !dragging {
                guard abs(dx) >= 3 || abs(dy) >= 3 else { return }
                dragging = true
                onDragStart?()
            }
            setFrameOrigin(CGPoint(x: dragStart.origin.x + dx, y: dragStart.origin.y + dy))
        }

        private func finishDrag(at pointer: CGPoint?) {
            dragStart = nil
            guard dragging else { return }
            dragging = false
            onDragEnd?(pointer)
        }
    }
}

private struct DesktopScene: View {
    let model: CompanionModel
    let left: Bool
    let occupied: Bool
    let connected: Bool
    let outing: DesktopOuting
    let toggleOuting: () -> Void
    let sendHome: () -> Void

    private var trigger: StudioTrigger {
        if model.display.failureCode == .usageLimitExceeded { return .usageExhausted }
        if model.display.activity == .receivedPrompt { return .received }
        return StudioTrigger(rawValue: model.display.status.rawValue) ?? .idle
    }

    var body: some View {
        ZStack {
            TimelineView(.everyMinute) { tick in
                StudyBackdrop(landscape: WindowLandscape(date: tick.date, report: model.peripheral.roomWeather))
            }
            .allowsHitTesting(false)
            if occupied {
                let motion = model.crossing.arrival
                DesktopResident(left: left, trigger: trigger, outing: outing,
                                arrival: motion?.status == model.display.status.rawValue ? motion : nil,
                                sendHome: sendHome)
                    .id(left)
                    .help(model.language.text("desktop.return"))
            }
            HStack(spacing: 5) {
                Image(systemName: connected ? "iphone" : "iphone.slash")
                Text(model.language.text(occupied ? model.display.failureCode?.localizationKey
                    ?? model.display.status.localizationKey : connected ? "desktop.empty" : "desktop.disconnected"))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Color(red: 0.19, green: 0.15, blue: 0.21), in: Capsule())
            .frame(maxWidth: 168)
            .position(x: 128, y: 18)
            .allowsHitTesting(false)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 24)
                .background(.black.opacity(0.45), in: Capsule())
                .position(x: 234, y: 18)
                .help(model.language.text("desktop.move"))
                .accessibilityLabel(model.language.text("desktop.move"))
            if occupied {
                Button(action: toggleOuting) {
                    Label(model.language.text(outing.allowed ? "desktop.stay" : "desktop.explore"),
                          systemImage: outing.allowed ? "house.fill" : "figure.walk")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal, 10).frame(height: 24)
                        .foregroundStyle(.white)
                        .background(outing.allowed ? Color(red: 0.12, green: 0.37, blue: 0.34)
                                    : Color(red: 0.26, green: 0.18, blue: 0.27), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .position(x: 128, y: 152)
            }
            if occupied && !outing.outside {
                Image(systemName: left ? "chevron.left.2" : "chevron.right.2")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(5).background(.black.opacity(0.5), in: Circle())
                    .position(x: left ? 16 : 240, y: 112)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 256, height: 168)
        .coordinateSpace(name: "desktopRoom")
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.28), lineWidth: 2))
    }
}

private struct DesktopResident: View {
    let left: Bool
    let trigger: StudioTrigger
    let outing: DesktopOuting
    let arrival: CrossingMotion?
    let sendHome: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var drag: CGSize = .zero
    @State private var arrived = false
    @State private var departing = false
    @State private var wardrobe = RoomActions()
    @State private var chosen: StudioActionAsset?
    @State private var latestTrigger: StudioTrigger?
    @State private var loadedTrigger: StudioTrigger?

    var body: some View {
        let incoming = latestTrigger == nil ? arrival.flatMap { StudioBuiltinAction(rawValue: $0.action) } : nil
        let fallback = incoming ?? trigger.defaults.first ?? (trigger == .usageExhausted ? .puzzled : .daydream)
        let resting = reduced || arrived
        let outside = outing.outside
        StudioActionArt(asset: chosen ?? .builtin(fallback, nil), inset: 0,
                        showsCheckerboard: false, playRevision: reduced || outside ? nil : 1)
            .frame(width: 100, height: 106)
            .opacity(outside ? 0 : 1)
            .onChange(of: drag != .zero) { _, active in outing.setDragging(active) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("desktopRoom"))
                .updating($drag) { value, state, _ in
                    state = CGSize(width: min(128, max(-128, value.translation.width)),
                                   height: min(22, max(-41, value.translation.height)))
                }
                .onChanged { value in
                    let travel = value.translation.width * (left ? -1 : 1)
                    let edgeDistance = left ? value.location.x : 256 - value.location.x
                    guard !outing.outside, !departing, resting, travel >= 32, travel >= 96 || edgeDistance <= 20 else { return }
                    departing = true
                    sendHome()
                })
            .allowsHitTesting(!outside)
            .scaleEffect(x: fallback == .walking && left && latestTrigger == nil && chosen == nil ? -1 : 1, y: 1)
            .offset(x: resting ? drag.width : (left ? -178 : 178),
                    y: resting ? drag.height : -14)
            .animation(reduced ? nil : .easeInOut(duration: 0.2), value: outside)
            .animation(reduced ? nil : .spring(duration: 0.48, bounce: 0.23), value: arrived)
            .animation(reduced || drag != .zero ? nil : .easeOut(duration: 0.18), value: drag == .zero)
            .onAppear { arrived = true }
            .onChange(of: trigger) { _, next in latestTrigger = next }
            .task(id: outside ? nil : trigger) {
                guard !outside else { return }
                if loadedTrigger != trigger {
                    let first = latestTrigger == nil && arrival != nil
                    let selection = await wardrobe.pick(trigger, preferred: first ? arrival?.animationID : nil,
                                                        useIncoming: first && incoming != nil)
                    guard !Task.isCancelled else { return }
                    chosen = selection
                    loadedTrigger = trigger
                }
                guard trigger == .idle else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(Int.random(in: 10...16))) } catch { return }
                    guard let next = await wardrobe.pick(.idleRandom), !Task.isCancelled else { return }
                    chosen = next
                }
            }
    }
}

/// A visit retains a metadata index, never the Studio board of decoded thumbnails.
private actor RoomActions {
    private let library = StudioLibrary()
    private var settings: StudioBehaviorConfiguration?
    private var entries: [UUID: StudioLibraryEntry] = [:]
    private var overrides: [StudioBuiltinAction: StudioLibraryEntry] = [:]

    func pick(_ trigger: StudioTrigger, preferred: UUID? = nil, useIncoming: Bool = false) async -> StudioActionAsset? {
        if useIncoming && preferred == nil { return nil }
        if settings == nil {
            guard let list = try? await library.entries(), !Task.isCancelled,
                  let config = try? await library.behaviors(knownEntries: list), !Task.isCancelled else { return nil }
            for entry in list {
                entries[entry.id] = entry
                if let action = entry.builtinAction, overrides[action] == nil { overrides[action] = entry }
            }
            settings = config
        }
        guard let settings, !Task.isCancelled else { return nil }
        if let preferred, let entry = entries[preferred],
           let card = try? await library.resourceCard(for: entry), card.motion != nil { return .saved(card) }

        let edited = Set(overrides.keys)
        var candidates = settings[trigger].filter { $0.weight > 0 }
        while !candidates.isEmpty && !Task.isCancelled {
            var ticket = Int.random(in: 0..<candidates.reduce(0) { $0 + $1.weight })
            guard let index = candidates.firstIndex(where: { rule in
                ticket -= rule.weight
                return ticket < 0
            }) else { break }
            let id = candidates.remove(at: index).assetID
            if let builtin = StudioBuiltinAction(assetID: id) {
                let key = builtin.animationSource(edited: edited)
                guard settings.removedDefaults?.contains(key) != true else { continue }
                guard let entry = overrides[key] else { return .builtin(key, nil) }
                if let card = try? await library.resourceCard(for: entry), card.motion != nil {
                    return .builtin(key, card)
                }
            } else if let uuid = UUID(uuidString: id), let entry = entries[uuid],
                      let card = try? await library.resourceCard(for: entry), card.motion != nil {
                return .saved(card)
            }
        }
        return nil
    }
}

private struct StudyBackdrop: View {
    let landscape: WindowLandscape
    var body: some View {
        Canvas { context, _ in
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, _ r: CGFloat = 0) {
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                                  cornerRadius: r), with: .color(color))
            }
            let wood = Color(red: 0.41, green: 0.24, blue: 0.24)
            let honey = Color(red: 0.92, green: 0.65, blue: 0.40)
            let cream = Color(red: 1, green: 0.9, blue: 0.69)
            let light = landscape.lighting
            box(0, 0, 256, 168, light.floor)
            box(0, 0, 256, 110, light.wall)
            box(0, 0, 256, 110, cream.opacity(landscape.night ? 0.08 : 0.40))
            for x in stride(from: 0, to: 256, by: 16) {
                box(CGFloat(x), 0, 1, 110, honey.opacity(0.4))
            }
            box(0, 106, 256, 8, wood)
            for y in [126, 143, 162] { box(0, CGFloat(y), 256, 2, wood.opacity(0.35)) }
            box(52, 120, 152, 38, wood, 19)
            box(54, 120, 148, 35, .teal, 18)
            box(60, 124, 136, 26, cream, 13)
            box(62, 126, 132, 22, .teal, 12)
            box(0, 0, 256, 168, Color.black.opacity(landscape.cover * 0.18))
            let canvas = RoomDrawing(context: context)
            canvas.polygon([CGPoint(x: 12, y: 112), CGPoint(x: 87, y: 112),
                            CGPoint(x: 144, y: 168), CGPoint(x: 23, y: 168)], light.glow.opacity(landscape.beam))
            box(6, 23, 89, 74, wood, 5)
            var glass = canvas
            glass.context.translateBy(x: 6, y: 23)
            glass.context.scaleBy(x: 89.0 / 120, y: 74.0 / 96)
            landscape.draw(glass)
            box(49, 26, 3, 68, wood)
            box(8, 66, 85, 3, wood)
            box(3, 94, 95, 5, honey, 2)
            // Books and a potted succulent.
            box(181, 54, 62, 62, wood, 3)
            for shelf in [79, 107] {
                for (i, color) in [Color.teal, cream, .orange, .pink, honey, .mint].enumerated() {
                    let h = CGFloat(16 + (shelf + i * 5) % 8)
                    let x = CGFloat(186 + i * 9)
                    box(x, CGFloat(shelf) - h, 7, h, color, 1)
                    box(x, CGFloat(shelf - 5), 7, 2, wood.opacity(0.5))
                }
            }
            box(219, 20, 9, 22, .teal, 5)
            box(210, 27, 12, 16, .green, 6)
            box(225, 30, 12, 13, .green, 6)
            box(212, 39, 23, 15, .orange, 4)
            box(210, 38, 27, 5, wood, 2)
        }
    }
}
