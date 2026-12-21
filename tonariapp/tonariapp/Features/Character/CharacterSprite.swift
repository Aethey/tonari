import CoreGraphics
import Foundation
import SwiftUI

private enum CharacterClip: String {
    case walk, sit, sleep, think, coffee, confused, music, relax, work

    init(action: CharacterAction) {
        switch action {
        case .sleeping: self = .sleep
        case .reading, .focus: self = .think
        case .typing, .lookup, .inspect, .proofread, .work: self = .work
        case .coffee: self = .coffee
        case .puzzled: self = .confused
        case .listeningToMusic: self = .music
        case .atEase, .wakingUp, .celebrate: self = .relax
        case .walking, .greeting, .callOut, .waitingForInput: self = .walk
        case .offline, .holdPosition, .daydream, .deskPause: self = .sit
        }
    }

    var pixelSize: CGSize {
        switch self {
        case .walk: CGSize(width: 431, height: 606)
        case .think: CGSize(width: 443, height: 634)
        case .sit: CGSize(width: 436, height: 609)
        case .sleep: CGSize(width: 490, height: 579)
        case .coffee: CGSize(width: 510, height: 636)
        case .confused: CGSize(width: 482, height: 635)
        case .music: CGSize(width: 493, height: 644)
        case .relax: CGSize(width: 515, height: 623)
        case .work: CGSize(width: 543, height: 633)
        }
    }

    var displayScale: CGFloat {
        switch self {
        case .walk, .think, .sit: 1
        default: 0.84
        }
    }

    var frameDuration: TimeInterval {
        switch self {
        case .walk: 0.26
        case .sit: 0.42
        case .sleep: 0.76
        case .think: 0.52
        case .coffee: 0.48
        case .confused: 0.34
        case .music: 0.64
        case .relax: 0.56
        case .work: 0.72
        }
    }

    var playsOnce: Bool {
        switch self {
        case .sit, .coffee, .confused, .relax: true
        default: false
        }
    }

    static let frameCount = 4
    static let riseFrameDuration: TimeInterval = 0.18

    var playDuration: TimeInterval { Double(Self.frameCount) * frameDuration }

    func frameName(at elapsed: TimeInterval, isStill: Bool, isRising: Bool) -> String {
        let last = Self.frameCount - 1
        let step = isStill ? 0 : Int(elapsed / frameDuration)
        let frame: Int
        if isRising {
            frame = max(0, last - Int(elapsed / Self.riseFrameDuration))
        } else if playsOnce {
            frame = isStill ? last : min(step, last)
        } else {
            frame = step % Self.frameCount
        }
        return "tonari-\(rawValue)-\(String(format: "%03d", frame))"
    }
}

private struct CharacterWalk {
    private struct Leg {
        let start: CharacterSpot
        let end: CharacterSpot
        let length: CGFloat
    }

    private let legs: [Leg]
    private let length: CGFloat
    let duration: TimeInterval
    let facesRight: Bool

    init(from start: CharacterSpot, to destination: CharacterSpot, roomWidth: CGFloat, facesRight: Bool) {
        let crossesRoom = start.across != destination.across
        let waypoints = crossesRoom ? [start, start.onWalkway, destination.onWalkway, destination] : [start, destination]
        let legs = zip(waypoints, waypoints.dropFirst()).compactMap { from, to -> Leg? in
            let length = from.distance(to: to, roomWidth: roomWidth)
            return length > 0 ? Leg(start: from, end: to, length: length) : nil
        }
        let length = legs.reduce(CGFloat.zero) { $0 + $1.length }
        self.legs = legs
        self.length = length
        duration = max(0.75, Double(length) / 132)
        self.facesRight = crossesRoom ? destination.across > start.across : facesRight
    }

    func position(at elapsed: TimeInterval, destination: CharacterSpot) -> CharacterSpot {
        guard elapsed < duration else { return destination }
        let progress = CGFloat(elapsed / duration)
        let eased = progress * progress * (3 - 2 * progress)
        var distance = eased * length
        for leg in legs {
            if distance < leg.length { return leg.start.moved(toward: leg.end, by: distance / leg.length) }
            distance -= leg.length
        }
        return destination
    }
}

private struct CharacterPose {
    enum ImportedPlayback { case playing, reduced, finished }

    struct WalkArtwork: Equatable {
        let animation: ImportedCharacterAnimation
        let entry: Date
    }

    enum Phase {
        case walking(CharacterWalk, WalkArtwork?)
        case rising
        case once(CharacterClip)
        case looping(CharacterClip)
        case still(CharacterClip)
        case imported(ImportedCharacterAnimation, CharacterClip, entry: Date, playback: ImportedPlayback)
    }

    let phase: Phase
    let spot: CharacterSpot
    let startedAt: Date
    let facesRight: Bool

    var clip: CharacterClip {
        switch phase {
        case .walking: .walk
        case .rising: .sit
        case .once(let clip), .looping(let clip), .still(let clip): clip
        case .imported(_, let fallback, _, _): fallback
        }
    }

    var walk: CharacterWalk? {
        if case .walking(let walk, _) = phase { return walk }
        return nil
    }

    var walkArtwork: WalkArtwork? {
        if case .walking(_, let artwork) = phase { return artwork }
        return nil
    }

    var isStill: Bool {
        switch phase {
        case .still, .imported(_, _, _, .reduced), .imported(_, _, _, .finished): true
        default: false
        }
    }

    var importedAnimation: ImportedCharacterAnimation? {
        if case .imported(let animation, _, _, _) = phase { return animation }
        return walkArtwork?.animation
    }

    func shows(_ animation: ImportedCharacterAnimation, enteredAt: Date) -> Bool {
        if case .imported(let current, _, let entry, let playback) = phase {
            return current == animation && entry == enteredAt && playback != .reduced
        }
        return false
    }

    func importedFrame(at date: Date) -> (url: URL, entry: Date)? {
        if let artwork = walkArtwork {
            return artwork.animation.frame(at: elapsed(at: date)).map { ($0, artwork.entry) }
        }
        guard case .imported(let animation, _, let entry, let playback) = phase else { return nil }
        let elapsed = playback == .finished ? animation.duration : elapsed(at: date)
        return animation.frame(at: elapsed, reduced: playback == .reduced).map { ($0, entry) }
    }

    var isSittingDown: Bool {
        if case .once(.sit) = phase { return true }
        return false
    }

    var isRising: Bool {
        if case .rising = phase { return true }
        return false
    }

    var isSeated: Bool { spot.usesSeat && clip != .walk }

    var frameInterval: TimeInterval {
        if walk != nil { return min(1.0 / 24.0, walkArtwork?.animation.frameInterval ?? 1) }
        if isRising { return CharacterClip.riseFrameDuration }
        if let importedAnimation { return importedAnimation.frameInterval }
        return clip.frameDuration
    }

    func elapsed(at date: Date) -> TimeInterval {
        max(0, date.timeIntervalSince(startedAt))
    }

    func position(at date: Date) -> CharacterSpot {
        walk?.position(at: elapsed(at: date), destination: spot) ?? spot
    }

    func resumed(after seconds: TimeInterval) -> Self {
        Self(phase: phase, spot: spot, startedAt: startedAt.addingTimeInterval(seconds), facesRight: facesRight)
    }
}

struct CharacterSprite: View {
    private struct Request: Equatable {
        let action: CharacterAction
        let importedAnimation: ImportedCharacterAnimation?
        let enteredAt: Date
        let isPaused: Bool
        let reduceMotion: Bool
        let postToBoard: Bool
    }

    let layout: RoomLayout
    let crossing: PhoneCrossing
    let style: RoomStyle
    let completed: Bool
    let action: CharacterAction
    let importedAnimation: ImportedCharacterAnimation?
    let enteredAt: Date
    let bubble: String?
    let isPaused: Bool
    let motionPresented: (Date) -> Void
    @Binding var deskIsOccupied: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pose = CharacterPose(phase: .still(.sit), spot: .couch, startedAt: .now, facesRight: false)
    @State private var pausedAt: Date?
    @State private var stroll: (actionStartedAt: Date, destination: CharacterSpot)?
    @State private var postedAt: Date?
    @State private var posting: Date?
    @State private var announcedAt: Date?
    @State private var visibleCue: Date?

    @Environment(\.appStrings) private var strings
    @GestureState private var drag: CGSize? = nil
    @State private var landingY: CGFloat?

    private var canDrag: Bool {
        crossing.enabled && !crossing.onMac && !isPaused && !crossing.pending
    }

    private var exitRight: Bool {
        if let right = crossing.pendingRight { return right }
        if crossing.automaticEdge, let drag, drag.width != 0 { return drag.width > 0 }
        return crossing.phoneOnLeft
    }

    var body: some View {
        let request = Request(
            action: action, importedAnimation: importedAnimation,
            enteredAt: enteredAt,
            isPaused: isPaused || crossing.onMac || crossing.pending || drag != nil, reduceMotion: reduceMotion,
            postToBoard: completed && action == .celebrate && importedAnimation == nil && !reduceMotion
                && postedAt != enteredAt && (style == .notes || style == .guild || style == .magnets)
        )
        let presentation = pose
        let clip = presentation.clip
        let scale = layout.scale
        let spriteScale = scale * clip.displayScale * (108.0 / 634.0)
        let size = CGSize(width: clip.pixelSize.width * spriteScale, height: clip.pixelSize.height * spriteScale)
        let isStatic = request.isPaused || request.reduceMotion || presentation.isStill
        TimelineView(.animation(minimumInterval: presentation.frameInterval, paused: isStatic)) { timeline in
            let date = pausedAt ?? (isStatic ? Date.now : timeline.date)
            let foot = layout.characterFoot(at: presentation.position(at: date))

            let sprite = spriteRect(pose: presentation, foot: foot, fallbackSize: size)
            let displacement = offset(for: sprite)

            ZStack {
                Group {
                    if let animation = presentation.importedAnimation, let frame = presentation.importedFrame(at: date) {
                        importedSprite(animation, frame: frame.url, entry: frame.entry, pose: presentation, foot: foot, fallbackSize: size, rect: sprite)
                    } else {
                        ZStack(alignment: .bottom) {
                            if !presentation.isSeated {
                                shadow(width: size.width).offset(y: 4 * scale)
                            }
                            Image(clip.frameName(
                                at: presentation.elapsed(at: date), isStill: presentation.isStill, isRising: presentation.isRising
                            ))
                            .resizable()
                            .interpolation(.none)
                            .frame(width: size.width, height: size.height)
                            .scaleEffect(x: presentation.facesRight ? -1 : 1, y: 1)
                        }
                        .position(x: foot.x, y: foot.y - size.height / 2)
                    }
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .offset(displacement)
                .animation(reduceMotion || drag != nil ? nil : .easeOut(duration: 0.22), value: drag == nil)
                .animation(reduceMotion || crossing.onMac ? nil : .easeOut(duration: 0.36), value: crossing.onMac)
                .animation(reduceMotion || crossing.pending ? nil : .easeOut(duration: 0.22), value: crossing.pending)
                .opacity(crossing.onMac ? 0 : 1)

                if canDrag {
                    Color.clear
                        .frame(width: max(44, sprite.width), height: max(44, sprite.height))
                        .contentShape(Rectangle())
                        .gesture(crossingDrag(sprite))
                        .accessibilityElement()
                        .accessibilityLabel(Text(strings.text("crossing.send")))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            landingY = nil
                            crossing.cross()
                        }
                        .position(x: sprite.midX, y: sprite.midY)
                        .id(CrossingSurface(bounds: layout.bounds, phoneOnLeft: crossing.phoneOnLeft))
                }
                if !crossing.onMac && (drag != nil || crossing.pending) {
                    Image(systemName: crossing.pending ? "hourglass" : (exitRight ? "arrow.right" : "arrow.left"))
                        .font(.headline)
                        .foregroundStyle(RoomDrawing.cream)
                        .frame(width: 36, height: 36)
                        .background(RoomDrawing.ink, in: Circle())
                        .frame(maxWidth: .infinity, alignment: exitRight ? .trailing : .leading)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if request.postToBoard, posting == enteredAt, !request.isPaused {
                    BoardDelivery(style: style, hand: CGPoint(x: foot.x + 23 * scale, y: foot.y - 54 * scale),
                                  board: layout.board)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if let bubble, visibleCue == enteredAt, !request.isPaused {
                    speechBubble(bubble, at: foot)
                }
            }
        }
        .coordinateSpace(name: "characterRoom")
        .task(id: request) { await present(request) }
        .task(id: visibleCue) {
            guard visibleCue != nil else { return }
            if await wait(4) { visibleCue = nil }
        }
    }

    private func shadow(width: CGFloat) -> some View {
        Ellipse().fill(.black.opacity(0.28)).frame(width: width * 0.64, height: 9 * layout.scale)
    }

    private struct CrossingSurface: Hashable {
        let bounds: CGRect
        let phoneOnLeft: Bool
    }

    private func crossingDrag(_ rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("characterRoom"))
            .updating($drag) { value, state, _ in state = value.translation }
            .onChanged { value in
                guard canDrag else { return }
                let dx = value.translation.width
                let right = crossing.automaticEdge ? dx > 0 : crossing.phoneOnLeft
                let leading = right ? max(value.location.x, rect.midX + dx) : min(value.location.x, rect.midX + dx)
                let remaining = right ? layout.bounds.maxX - leading : leading - layout.bounds.minX
                guard (right ? dx : -dx) >= 16, remaining <= 36 else { return }
                landingY = rect.midY + value.translation.height
                crossing.cross(exitedRight: right)
            }
    }

    private func offset(for rect: CGRect) -> CGSize {
        let bounds = layout.bounds
        let right = crossing.onMac ? crossing.phoneOnLeft : exitRight
        if crossing.onMac {
            return CGSize(width: (right ? bounds.maxX + rect.width : bounds.minX - rect.width) - rect.midX, height: 0)
        }
        guard crossing.pending || (canDrag && drag != nil) else { return .zero }
        let edge = right ? bounds.maxX - 18 : bounds.minX + 18
        let x = crossing.pending ? edge : rect.midX + (drag?.width ?? 0)
        let y = crossing.pending ? (landingY ?? rect.midY) : rect.midY + (drag?.height ?? 0)
        return CGSize(width: min(bounds.maxX - 18, max(bounds.minX + 18, x)) - rect.midX,
                      height: min(bounds.maxY - rect.height / 2, max(bounds.minY + rect.height / 2, y)) - rect.midY)
    }

    private func spriteRect(pose: CharacterPose, foot: CGPoint, fallbackSize: CGSize) -> CGRect {
        guard let manifest = pose.importedAnimation?.manifest else {
            return CGRect(x: foot.x - fallbackSize.width / 2, y: foot.y - fallbackSize.height,
                          width: fallbackSize.width, height: fallbackSize.height)
        }
        let width = CGFloat(manifest.canvasWidth)
        let height = CGFloat(manifest.canvasHeight)
        let scale = manifest.baseBuiltinAssetID == nil
            ? min(154 / width, 108 / height) * layout.scale
            : min(fallbackSize.width / width, fallbackSize.height / height)
        let size = CGSize(width: width * scale, height: height * scale)
        let flipped = manifest.mirrorHorizontally != pose.facesRight
        let anchorX = CGFloat(flipped ? 1 - manifest.anchorX : manifest.anchorX)
        let anchorY = CGFloat(manifest.anchorY)
        return CGRect(x: foot.x - anchorX * size.width, y: foot.y - anchorY * size.height,
                      width: size.width, height: size.height)
    }

    private func importedSprite(
        _ animation: ImportedCharacterAnimation, frame: URL, entry: Date,
        pose: CharacterPose, foot: CGPoint, fallbackSize: CGSize, rect: CGRect
    ) -> some View {
        let flipped = animation.manifest.mirrorHorizontally != pose.facesRight
        return ZStack {
            if !pose.isSeated { shadow(width: fallbackSize.width).position(x: foot.x, y: foot.y) }
            ImportedCharacterFrame(url: frame, onPresented: { motionPresented(entry) }) { image in
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: rect.width, height: rect.height)
                        .scaleEffect(x: flipped ? -1 : 1, y: 1)
                        .position(x: rect.midX, y: rect.midY)
                } else {
                    Image(pose.clip.frameName(at: 0, isStill: true, isRising: false))
                        .resizable()
                        .interpolation(.none)
                        .frame(width: fallbackSize.width, height: fallbackSize.height)
                        .position(x: foot.x, y: foot.y - fallbackSize.height / 2)
                }
            }
            .id(entry)
        }
    }

    private func present(_ request: Request) async {
        guard !Task.isCancelled else { return }
        let now = Date.now
        let start = pose.position(at: pausedAt ?? now)
        if request.action == .offline || (request.action == .holdPosition && !request.isPaused) {
            let clip: CharacterClip = pose.isSeated ? .sit : .walk
            show(.still(clip), at: start, facesRight: pose.facesRight)
            pausedAt = nil
            if request.action == .holdPosition { _ = announce(request) }
            return
        }
        if request.isPaused {
            if pausedAt == nil { pausedAt = now }
            return
        }
        if let pausedAt {
            pose = pose.resumed(after: now.timeIntervalSince(pausedAt))
            self.pausedAt = nil
        }

        let destination = request.postToBoard ? CharacterSpot.bookshelf : destination(for: request, from: start)
        let clip = CharacterClip(action: request.action)
        let walkArtwork = clip == .walk
            ? request.importedAnimation.flatMap { animation in
                animation.manifest.baseBuiltinAssetID.map { _ in
                    CharacterPose.WalkArtwork(animation: animation, entry: request.enteredAt)
                }
            }
            : nil
        if request.reduceMotion {
            if let animation = request.importedAnimation {
                show(.imported(animation, clip, entry: request.enteredAt, playback: .reduced), at: destination)
            } else {
                show(.still(clip), at: destination)
                motionPresented(request.enteredAt)
            }
            _ = announce(request)
            return
        }

        if start != destination || pose.walk != nil {
            if pose.isSeated, !(await standUp(at: start)) { return }
            let walk: CharacterWalk
            if let current = pose.walk, pose.spot == destination {
                walk = current
                if pose.walkArtwork != walkArtwork {
                    show(.walking(walk, walkArtwork), at: destination, facesRight: walk.facesRight,
                         elapsed: pose.elapsed(at: .now))
                }
            } else {
                walk = CharacterWalk(from: start, to: destination, roomWidth: layout.logicalWidth, facesRight: pose.facesRight)
                show(.walking(walk, walkArtwork), at: destination, facesRight: walk.facesRight)
            }
            let remaining = walk.duration - pose.elapsed(at: .now)
            if remaining > 0, !(await wait(remaining)) { return }
        }
        if destination.usesSeat, !pose.isSeated || pose.isSittingDown || pose.isRising {
            guard await playOnce(.sit, at: destination) else { return }
        }

        if request.postToBoard {
            show(.still(.walk), at: destination, facesRight: true)
            posting = request.enteredAt
            guard await wait(0.94), !Task.isCancelled else { return }
            posting = nil
            postedAt = request.enteredAt
            return
        }
        let announced = announce(request)
        if request.action == .sleeping, pose.clip != .sleep {
            guard await playOnce(.relax, at: destination) else { return }
        }
        if let animation = request.importedAnimation {
            if !pose.shows(animation, enteredAt: request.enteredAt) || pose.spot != destination {
                let wasWalking = pose.walkArtwork == walkArtwork && walkArtwork != nil
                show(.imported(animation, clip, entry: request.enteredAt, playback: .playing), at: destination,
                     facesRight: clip == .walk && pose.facesRight, elapsed: wasWalking ? pose.elapsed(at: .now) : 0)
            }
            guard animation.manifest.playback != .loop, !pose.isStill else { return }
            let remaining = animation.duration - pose.elapsed(at: .now)
            if remaining > 0, !(await wait(remaining)) { return }
            guard !Task.isCancelled else { return }
            show(.imported(animation, clip, entry: request.enteredAt, playback: .finished), at: destination,
                 facesRight: pose.facesRight)
            return
        }
        if clip == .walk {
            show(.still(.walk), at: destination, facesRight: pose.facesRight)
        } else if clip.playsOnce {
            let restart = announced && (request.action == .celebrate || request.action == .puzzled)
            motionPresented(request.enteredAt)
            _ = await playOnce(clip, at: destination, restart: restart)
            return
        } else if pose.clip != clip || pose.isStill || pose.importedAnimation != nil {
            show(.looping(clip), at: destination)
        }
        motionPresented(request.enteredAt)
    }

    private func destination(for request: Request, from start: CharacterSpot) -> CharacterSpot {
        switch request.action {
        case .walking:
            if let stroll, stroll.actionStartedAt == request.enteredAt { return stroll.destination }
            let next: CharacterSpot = start.across < 0.55 ? .endOfRug : .rug
            stroll = (request.enteredAt, next)
            return next
        case .typing, .lookup, .inspect, .proofread, .work, .deskPause, .puzzled: return .desk
        case .focus: return .besideDesk
        case .reading: return .bookshelf
        case .sleeping, .wakingUp: return .windowSeat
        case .greeting, .callOut, .waitingForInput: return .rug
        case .offline, .holdPosition, .daydream, .coffee, .listeningToMusic, .atEase, .celebrate: return .couch
        }
    }

    private func show(_ phase: CharacterPose.Phase, at spot: CharacterSpot, facesRight: Bool = false, elapsed: TimeInterval = 0) {
        pose = CharacterPose(phase: phase, spot: spot, startedAt: Date.now.addingTimeInterval(-elapsed), facesRight: facesRight)
        deskIsOccupied = pose.isSeated && spot == .desk
    }

    private func standUp(at spot: CharacterSpot) async -> Bool {
        let frames = CharacterClip.frameCount
        let interval = CharacterClip.riseFrameDuration
        if !pose.isRising {
            let sitsAtFrame = pose.isSittingDown ? Int(pose.elapsed(at: .now) / CharacterClip.sit.frameDuration) : frames - 1
            let skippedFrames = max(0, frames - 1 - sitsAtFrame)
            show(.rising, at: spot, elapsed: Double(skippedFrames) * interval)
        }
        let remaining = Double(frames) * interval - pose.elapsed(at: .now)
        if remaining > 0 { return await wait(remaining) }
        return !Task.isCancelled
    }

    private func playOnce(_ clip: CharacterClip, at spot: CharacterSpot, restart: Bool = false) async -> Bool {
        guard !Task.isCancelled else { return false }
        if restart || pose.clip != clip || pose.spot != spot || pose.isRising || pose.importedAnimation != nil {
            show(.once(clip), at: spot)
        } else if pose.isStill {
            return true
        }

        let remaining = clip.playDuration - pose.elapsed(at: .now)
        if remaining > 0, !(await wait(remaining)) { return false }
        guard !Task.isCancelled else { return false }
        show(.still(clip), at: spot)
        return true
    }

    private func announce(_ request: Request) -> Bool {
        guard bubble != nil, announcedAt != request.enteredAt else { return false }
        announcedAt = request.enteredAt
        visibleCue = request.enteredAt
        return true
    }

    private func wait(_ seconds: TimeInterval) async -> Bool {
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return false }
        return !Task.isCancelled
    }

    private func speechBubble(_ text: String, at foot: CGPoint) -> some View {
        let board = layout.board
        let scale = layout.scale
        let bubbleY = foot.y - 110 * scale
        let clearsBoard = bubbleY >= board.maxY + 16 || foot.x + 57 < board.minX || foot.x - 57 > board.maxX
        let side: CGFloat = foot.x < layout.bounds.midX ? 1 : -1
        let x = clearsBoard ? foot.x : foot.x + side * 70 * scale
        return Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(RoomDrawing.ink)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(RoomDrawing.cream, in: RoundedRectangle(cornerRadius: 9))
            .position(
                x: min(layout.bounds.maxX - 62, max(layout.bounds.minX + 62, x)),
                y: clearsBoard ? bubbleY : board.maxY + 17)
    }
}

private struct ImportedCharacterFrame<Content: View>: View {
    let url: URL
    let onPresented: () -> Void
    @ViewBuilder let content: (CGImage?) -> Content
    @State private var image: CGImage?
    @State private var reportedPresentation = false

    var body: some View {
        content(image)
            .task(id: url) {
                let frame = await ImportedCharacterFrameCache.shared.image(at: url)
                guard !Task.isCancelled else { return }
                image = frame
                if frame != nil, !reportedPresentation {
                    reportedPresentation = true
                    onPresented()
                }
            }
    }
}

/// Transient completion mark, independent of the board's real task collection.
private struct BoardDelivery: View {
    let style: RoomStyle
    let hand: CGPoint
    let board: CGRect
    @State private var landed = false

    var body: some View {
        let destination = CGPoint(x: board.maxX - 43, y: board.minY + 24)
        Image(systemName: style == .guild ? "seal.fill" : "checkmark")
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(style.trim)
            .frame(width: 31, height: 28)
            .background(style.accent, in: RoundedRectangle(cornerRadius: 4))
            .rotationEffect(.degrees(landed ? 6 : -22))
            .scaleEffect(landed ? 0.68 : 1)
            .position(landed ? destination : hand)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.72)) { landed = true }
            }
    }
}
