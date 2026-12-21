import CoreGraphics
import Foundation
import ImageIO
import SwiftUI

nonisolated struct StudioActionMotion: Equatable, Sendable {
    enum Source: Equatable, Hashable, Sendable {
        case asset(String)
        case file(URL)
    }

    struct Frame: Equatable, Sendable {
        let source: Source
        let duration: TimeInterval
    }

    let frames: [Frame]
    let playback: StudioPlayback
}

nonisolated extension StudioBuiltinAction {
    private enum Clip: String {
        case walk, sit, sleep, think, coffee, confused, music, relax, work

        var timing: (Double, StudioPlayback) {
            switch self {
            case .walk: (0.26, .loop)
            case .sit: (0.42, .holdLast)
            case .sleep: (0.76, .loop)
            case .think: (0.52, .loop)
            case .coffee: (0.48, .holdLast)
            case .confused: (0.34, .holdLast)
            case .music: (0.64, .loop)
            case .relax: (0.56, .holdLast)
            case .work: (0.72, .loop)
            }
        }

        func image(_ index: Int) -> String { String(format: "tonari-%@-%03d", rawValue, index) }
    }

    private var clip: Clip {
        switch self {
        case .sleeping: .sleep
        case .reading, .focus: .think
        case .typing, .lookup, .inspect, .proofread, .work: .work
        case .coffee: .coffee
        case .puzzled: .confused
        case .listeningToMusic: .music
        case .atEase, .celebrate: .relax
        case .walking, .greeting, .callOut: .walk
        case .daydream, .deskPause: .sit
        }
    }

    var poster: String { clip.image(clip == .sit ? 3 : 0) }

    var motion: StudioActionMotion {
        let clip = clip
        let (duration, playback) = clip.timing
        return StudioActionMotion(frames: (0..<4).map {
            StudioActionMotion.Frame(source: .asset(clip.image($0)), duration: duration)
        }, playback: playback)
    }
}

nonisolated enum StudioActionAsset: Identifiable, Sendable {
    case builtin(StudioBuiltinAction, StudioResourceCard?)
    case saved(StudioResourceCard)

    static func catalog(resources: [StudioResourceCard], removing removedDefaults: Set<StudioBuiltinAction>) -> [Self] {
        let imported = resources.filter { $0.entry.builtinAction == nil }.map(Self.saved)
        let provided = StudioBuiltinAction.allCases.compactMap { action -> Self? in
            guard !removedDefaults.contains(action) else { return nil }
            let edited = resources.first { $0.entry.builtinAction == action }
            guard action == action.frameSet || edited != nil else { return nil }
            return .builtin(action, edited)
        }
        return imported + provided
    }

    var defaultAction: StudioBuiltinAction? {
        if case .builtin(let action, _) = self { return action }
        return nil
    }

    var isDefaultAsset: Bool {
        guard let action = defaultAction else { return false }
        return action == action.frameSet
    }

    var storedCard: StudioResourceCard? {
        switch self {
        case .builtin(_, let override): override
        case .saved(let card): card
        }
    }

    var id: String {
        switch self {
        case .builtin(let action, _): action.assetID
        case .saved(let card): card.assetID
        }
    }

    func name(in language: TonariLanguage) -> String {
        switch self {
        case .builtin(let action, let override): override?.entry.name ?? language.text("studio.builtin." + action.rawValue)
        case .saved(let card): card.entry.name
        }
    }

    var motion: StudioActionMotion? {
        switch self {
        case .builtin(let action, let override): override != nil ? override?.motion : action.motion
        case .saved(let card): card.motion
        }
    }

    var mirror: Bool { storedCard?.mirror ?? false }
}

private actor StudioPreviewReader {
    static let shared = StudioPreviewReader()

    func read(_ url: URL) -> CGImage? {
        guard !Task.isCancelled, let file = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(file, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}

struct StudioActionArt: View {
    private struct PlayRequest: Equatable {
        let motion: StudioActionMotion?
        let revision: Int?
    }

    let asset: StudioActionAsset
    var inset: CGFloat = 5
    var showsCheckerboard = true
    var playRevision: Int? = nil
    var onPlaybackFinished: (() -> Void)? = nil
    @State private var current: StudioActionMotion.Source?
    @State private var decoded: CGImage?

    var body: some View {
        let request = PlayRequest(motion: playRevision == nil ? nil : asset.motion, revision: playRevision)
        ZStack {
            if showsCheckerboard { StudioCheckerboard() }
            artwork
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(inset)
                .scaleEffect(x: asset.mirror ? -1 : 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityHidden(true)
        .task(id: request) {
            current = nil
            decoded = nil
            guard let motion = request.motion, !motion.frames.isEmpty else { return }
            await play(motion)
            if !Task.isCancelled { onPlaybackFinished?() }
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if case .asset(let name) = current {
            Image(name).resizable().interpolation(.none).scaledToFit()
        } else if let decoded {
            Image(decorative: decoded, scale: 1).resizable().interpolation(.none).scaledToFit()
        } else if let thumbnail = asset.storedCard?.thumbnail {
            Image(decorative: thumbnail, scale: 1).resizable().interpolation(.none).scaledToFit()
        } else if case .builtin(let action, nil) = asset {
            Image(action.poster).resizable().interpolation(.none).scaledToFit()
        }
    }

    private func play(_ motion: StudioActionMotion) async {
        var cache: [URL: CGImage] = [:]
        var index = 0
        while !Task.isCancelled {
            let frame = motion.frames[index]
            var image: CGImage?
            if case .file(let url) = frame.source {
                image = cache[url]
                if image == nil {
                    image = await StudioPreviewReader.shared.read(url)
                    if let image, cache.count < 16 { cache[url] = image }
                }
            }
            guard !Task.isCancelled else { return }
            decoded = image
            current = frame.source
            if index == motion.frames.count - 1 && motion.playback == .holdLast { return }
            do { try await Task.sleep(for: .seconds(frame.duration)) } catch { return }
            if index + 1 < motion.frames.count {
                index += 1
            } else if motion.playback == .loop, motion.frames.count > 1 {
                index = 0
            } else {
                decoded = nil
                current = nil
                return
            }
        }
    }
}
