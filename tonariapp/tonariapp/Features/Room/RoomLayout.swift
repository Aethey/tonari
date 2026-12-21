import CoreGraphics
import SwiftUI

struct CharacterSpot: Equatable {
    let across: CGFloat
    let depth: CGFloat

    static let desk = Self(across: 0.17, depth: 0)
    static let besideDesk = Self(across: 0.23, depth: 29)
    static let rug = Self(across: 0.40, depth: 40)
    static let bookshelf = Self(across: 0.42, depth: 25)
    static let couch = Self(across: 0.58, depth: 0)
    static let windowSeat = Self(across: 0.85, depth: 0)
    static let endOfRug = Self(across: 0.72, depth: 40)

    var usesSeat: Bool { self == .desk || self == .couch || self == .windowSeat }

    var onWalkway: Self { Self(across: across, depth: Self.rug.depth) }

    func moved(toward destination: Self, by progress: CGFloat) -> Self {
        Self(
            across: across + (destination.across - across) * progress,
            depth: depth + (destination.depth - depth) * progress)
    }

    func distance(to destination: Self, roomWidth: CGFloat) -> CGFloat {
        hypot(roomWidth * (destination.across - across), destination.depth - depth)
    }
}

struct RoomLayout {
    let bounds: CGRect
    let isLandscape: Bool
    let floorLine: CGFloat
    let board: CGRect
    let window: CGRect
    let clock: CGRect
    let scale: CGFloat
    private let floorOrigin: CGFloat
    private let width: CGFloat

    var logicalWidth: CGFloat { width / scale }

    init(size: CGSize, safeArea: EdgeInsets) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        let landscape = w > h * 1.12
        let scale = min(1.65, w / 410, h / (landscape ? 312 : 440))
        width = w
        self.scale = scale
        isLandscape = landscape
        bounds = CGRect(
            x: -safeArea.leading, y: -safeArea.top,
            width: w + safeArea.leading + safeArea.trailing,
            height: h + safeArea.top + safeArea.bottom)
        let footY = h - max(h * 0.18, 74 * scale)
        floorOrigin = footY
        floorLine = footY - 46 * scale

        if landscape {
            let boardWidth = min(600, w * 0.486)
            board = CGRect(
                x: w * 0.223, y: h * 0.045,
                width: boardWidth, height: min(246, h * 0.43))
        } else {
            let boardWidth = min(600, w * 0.93)
            board = CGRect(
                x: (w - boardWidth) / 2, y: h * 0.045,
                width: boardWidth, height: min(274, h * 0.32))
        }
        // Keep the frame and sill clear of the task board in both orientations.
        let right = w - max(10, w * 0.032)
        let windowWidth = min(landscape ? 234 : 250, landscape ? right - board.maxX - 14 : w * 0.52)
        let windowTop = landscape ? h * 0.066 : board.maxY + max(14, h * 0.034)
        let windowHeight = min(windowWidth * 0.80, floorLine - windowTop - 22 * scale,
                               h * (landscape ? 0.46 : 0.245))
        window = CGRect(x: right - windowWidth, y: windowTop,
                        width: windowWidth, height: windowHeight)
        let clockWidth = min(112, w * (landscape ? 0.19 : 0.29))
        let clockHeight = min(55, h * (landscape ? 0.18 : 0.12))
        clock = CGRect(
            x: w * (landscape ? 0.12 : 0.22) - clockWidth / 2,
            y: windowTop + windowHeight * 0.42 - clockHeight / 2,
            width: clockWidth, height: clockHeight)
    }

    func characterFoot(at spot: CharacterSpot) -> CGPoint {
        CGPoint(x: width * spot.across, y: floorOrigin + spot.depth * scale)
    }
}
