import CoreGraphics
import Foundation

nonisolated struct StudioRect: Codable, Equatable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        let rect = rect.integral
        self.init(x: Int(rect.minX), y: Int(rect.minY), width: Int(rect.width), height: Int(rect.height))
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

nonisolated struct StudioSource: Sendable {
    let id: UUID
    let data: Data
    let image: CGImage
    var bounds: CGRect { CGRect(x: 0, y: 0, width: image.width, height: image.height) }
}

// Keep a temporary import grant active while an unsaved-changes prompt is open.
nonisolated final class StudioFileAccess: Sendable {
    let url: URL
    private let accessing: Bool

    init(_ url: URL) {
        self.url = url
        accessing = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if accessing { url.stopAccessingSecurityScopedResource() }
    }
}

nonisolated struct StudioFrame: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var sourceID: UUID
    var crop: StudioRect
    var bodyHint: StudioRect?
    var offsetX = 0
    var offsetY = 0
    var duration: Double?
}

nonisolated enum StudioSliceMode: String, Codable, CaseIterable, Sendable {
    case auto, grid, manual
}

nonisolated enum StudioAlignment: String, Codable, CaseIterable, Sendable {
    case bottom, center, preserveCanvas, custom
}

nonisolated enum StudioPlayback: String, Codable, CaseIterable, Sendable {
    case loop, once, holdLast
}

nonisolated struct StudioProcessing: Codable, Equatable, Sendable {
    var removeBackground = true
    var tolerance = 26
    var trim = true
    var alignment = StudioAlignment.bottom
    var anchorX = 0.5
    var anchorY = 0.85
    var padding = 12
    var scale = 1.0
}

nonisolated struct StudioDocument: Codable, Equatable, Sendable {
    var version = 1
    var id = UUID()
    var characterID = "tonari"
    var name = ""
    var builtinAction: StudioBuiltinAction?
    var sheetID: UUID?
    var frames: [StudioFrame] = []
    var mode = StudioSliceMode.auto
    var expected = 4
    var columns = 4
    var rows = 1
    var processing = StudioProcessing()
    var interval = 0.125
    var playback = StudioPlayback.loop
    var reverse = false
    var mirror = false

    var sourceIDs: Set<UUID> {
        Set(frames.map(\.sourceID) + [sheetID].compactMap { $0 })
    }

    func duration(of frame: StudioFrame) -> Double {
        min(10, max(1.0 / 60, frame.duration ?? interval))
    }
}

// The runtime reads the manifest and Frames only. Source pixels and editing controls stay with the library project.
nonisolated struct StudioManifest: Codable, Sendable {
    struct Frame: Codable, Sendable {
        let id: UUID
        let file: String
        let duration: Double
    }

    let version: Int
    let actionID: UUID
    let characterID: String
    var name: String
    let baseBuiltinAssetID: String?
    let canvasWidth: Int
    let canvasHeight: Int
    let anchorX: Double
    let anchorY: Double
    let playback: StudioPlayback
    let reverse: Bool
    let mirrorHorizontally: Bool
    let frames: [Frame]

    enum CodingKeys: String, CodingKey {
        case version, actionID, characterID, name, baseBuiltinAssetID, canvasWidth, canvasHeight
        case anchorX, anchorY, playback, reverse, mirrorHorizontally, frames
    }

    init(document: StudioDocument, canvas: CGSize, anchor: CGPoint) {
        version = 1
        actionID = document.id
        characterID = document.characterID
        name = document.name
        baseBuiltinAssetID = document.builtinAction?.assetID
        canvasWidth = Int(canvas.width)
        canvasHeight = Int(canvas.height)
        anchorX = anchor.x / max(1, canvas.width)
        anchorY = anchor.y / max(1, canvas.height)
        playback = document.playback
        reverse = document.reverse
        mirrorHorizontally = document.mirror
        frames = document.frames.enumerated().map { index, frame in
            Frame(id: frame.id, file: Self.filename(index), duration: document.duration(of: frame))
        }
    }

    static func filename(_ index: Int) -> String { String(format: "frame-%03d.png", index) }
}

nonisolated enum StudioFailure: Error, Sendable {
    case image, imageLimit, noFrames, noForeground, canvasLimit, library, name, occupied, destination

    var key: String {
        switch self {
        case .image: "invalidImage"
        case .imageLimit: "imageLimit"
        case .noFrames: "noFrames"
        case .noForeground: "noForeground"
        case .canvasLimit: "canvasLimit"
        case .library: "libraryError"
        case .name: "nameRequired"
        case .occupied: "occupied"
        case .destination: "destinationError"
        }
    }
}
