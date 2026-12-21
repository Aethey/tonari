import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated struct StudioLibraryEntry: Identifiable, Sendable {
    let id: UUID
    let name: String
    let modified: Date
    let builtinAction: StudioBuiltinAction?
}

nonisolated enum StudioExport: Sendable {
    case frames, package
}

actor StudioLibrary {
    private let renderer = StudioRenderer()
    private let manager = FileManager.default
    private let character = "tonari"

    func entries() throws -> [StudioLibraryEntry] {
        let root = try actionsDirectory()
        let settings = try? readBehaviors()
        return try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                options: [.skipsHiddenFiles]).compactMap { url in
            guard let id = UUID(uuidString: url.lastPathComponent),
                  settings?.removedResources?.contains(id) != true,
                  let document = try? readDocument(at: url), document.id == id,
                  document.builtinAction.map({ settings?.removedDefaults?.contains($0) != true }) ?? true else { return nil }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return StudioLibraryEntry(id: id, name: document.name, modified: modified ?? .distantPast,
                                      builtinAction: document.builtinAction)
        }.sorted { $0.modified > $1.modified }
    }

    func open(_ id: UUID) throws -> (StudioDocument, [UUID: StudioSource]) {
        let folder = try location(id)
        let document = try readDocument(at: folder)
        guard document.id == id, let sheetID = document.sheetID else { throw StudioFailure.library }
        var sources: [UUID: StudioSource] = [:]
        for id in document.sourceIDs {
            sources[id] = try StudioImages.read(sourceURL(id, in: folder), id: id)
        }
        guard sources[sheetID] != nil,
              document.frames.allSatisfy({ frame in
                  guard let available = sources[frame.sourceID]?.bounds else { return false }
                  return available.contains(frame.crop.cgRect)
              }) else { throw StudioFailure.library }
        return (document, sources)
    }

    func openBuiltin(_ action: StudioBuiltinAction) throws -> (StudioDocument, [UUID: StudioSource])? {
        guard let entry = try entries().first(where: { $0.builtinAction == action }) else { return nil }
        return try open(entry.id)
    }

    func restoreBuiltinDefault(_ action: StudioBuiltinAction) throws {
        for entry in try entries() where entry.builtinAction == action {
            try manager.removeItem(at: location(entry.id))
        }
    }

    func save(_ document: StudioDocument, sources: [UUID: StudioSource]) async throws {
        defer { Task { await renderer.discardCache() } }
        let folder = try location(document.id)
        let staging = folder.deletingLastPathComponent().appending(path: "." + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: staging.appending(path: "Sources"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        for id in document.sourceIDs {
            guard let source = sources[id] else { throw StudioFailure.library }
            try source.data.write(to: sourceURL(id, in: staging), options: .atomic)
        }
        try encode(document, at: staging.appending(path: "project.json"))
        let frames = staging.appending(path: "Frames", directoryHint: .isDirectory)
        let manifest: StudioManifest
        if let renamed = savedManifestForRename(document, in: folder) {
            try manager.copyItem(at: folder.appending(path: "Frames", directoryHint: .isDirectory), to: frames)
            manifest = renamed
        } else {
            manifest = try await renderer.writeFrames(document, sources: sources, to: frames)
        }
        try encode(manifest, at: staging.appending(path: "manifest.json"))
        let settings = try? readBehaviors()
        guard settings?.removedResources?.contains(document.id) != true,
              document.builtinAction.map({ settings?.removedDefaults?.contains($0) != true }) ?? true else {
            throw StudioFailure.library
        }
        if manager.fileExists(atPath: folder.path) {
            _ = try manager.replaceItemAt(folder, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: folder)
        }
    }

    private func savedManifestForRename(_ document: StudioDocument, in folder: URL) -> StudioManifest? {
        guard var saved = try? readDocument(at: folder), saved.name != document.name else { return nil }
        saved.name = document.name
        guard saved == document, var manifest = try? readManifest(at: folder),
              manifest.actionID == document.id, manifest.frames.count == document.frames.count,
              manifest.frames.allSatisfy({ manager.fileExists(atPath: frameURL($0.file, in: folder).path) })
        else { return nil }
        // Preserve the published PNG bytes so a rename stays a metadata-only change.
        manifest.name = document.name
        return manifest
    }

    func deleteAction(_ asset: StudioActionAsset, updating configuration: StudioBehaviorConfiguration)
        throws -> (StudioBehaviorConfiguration, Set<String>) {
        let entries = try entries()
        let removed = entries.filter { entry in
            if let action = asset.defaultAction { return entry.builtinAction == action }
            return entry.id == asset.storedCard?.id
        }
        let removedIDs = Set(removed.map(\.id))
        var assetIDs = Set(removedIDs.map { $0.uuidString.lowercased() }).union([asset.id])
        if let action = asset.defaultAction {
            let edited = Set(entries.compactMap(\.builtinAction))
            let roles = StudioBuiltinAction.allCases.filter { $0.animationSource(edited: edited) == action }
            assetIDs.formUnion(roles.map(\.assetID))
        }
        var updated = configuration
        updated.removeAsset(assetIDs, defaultAction: asset.defaultAction)
        // Other stale rules may already exist. Deleting this asset keeps them editable.
        try updated.validate(resourceIDs: updated.resourceIDs)
        let root = try actionsDirectory()
        do {
            // Commit the hidden entries and their bindings together before removing their files.
            try encode(updated, at: behaviorURL())
        } catch {
            throw StudioBehaviorFailure.deleteFailed
        }
        for id in removedIDs { try? manager.removeItem(at: root.appendingPathComponent(id.uuidString)) }
        return (updated, assetIDs)
    }

    func resourceBoard() throws -> [StudioResourceCard] {
        try entries().map { try resourceCard(for: $0) }
    }

    func resourceCard(for entry: StudioLibraryEntry) throws -> StudioResourceCard {
        let folder = try location(entry.id)
        let manifest = try? readManifest(at: folder)
        let motion = manifest.flatMap { manifest -> StudioActionMotion? in
            guard !manifest.frames.isEmpty,
                  manifest.frames.enumerated().allSatisfy({ index, frame in
                      frame.file == StudioManifest.filename(index) && ((1.0 / 60)...10).contains(frame.duration)
                  }) else { return nil }
            let frames = manifest.frames.map {
                StudioActionMotion.Frame(source: .file(frameURL($0.file, in: folder)), duration: $0.duration)
            }
            return StudioActionMotion(frames: manifest.reverse ? Array(frames.reversed()) : frames,
                                      playback: manifest.playback)
        }
        var thumbnail: CGImage?
        if case .file(let url) = motion?.frames.first?.source,
           let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 192
            ] as CFDictionary)
        }
        return StudioResourceCard(entry: entry, thumbnail: thumbnail, motion: thumbnail == nil ? nil : motion,
                                  mirror: manifest?.mirrorHorizontally == true,
                                  frameCount: manifest?.frames.count ?? 0,
                                  size: manifest.map { CGSize(width: $0.canvasWidth, height: $0.canvasHeight) })
    }

    func behaviors(knownEntries: [StudioLibraryEntry]? = nil) throws -> StudioBehaviorConfiguration {
        guard var configuration = try readBehaviors() else { return .defaults }
        let edited = Set(try (knownEntries ?? entries()).compactMap(\.builtinAction))
        configuration.removeObsoleteDefaults(edited: edited)
        // Keep valid but stale references editable so missing resources can be relinked.
        try configuration.validate(resourceIDs: configuration.resourceIDs)
        configuration.mergeDuplicateBindings(edited: edited)
        configuration.fillMissingGroups(edited: edited)
        return configuration
    }

    private func readBehaviors() throws -> StudioBehaviorConfiguration? {
        let url = try behaviorURL()
        guard manager.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(StudioBehaviorConfiguration.self, from: Data(contentsOf: url))
    }

    func saveBehaviors(_ configuration: StudioBehaviorConfiguration) throws {
        try configuration.validate(resourceIDs: Set(entries().map(\.id)))
        try encode(configuration, at: behaviorURL())
    }

    func prepareProfileSync(_ configuration: StudioBehaviorConfiguration) throws -> StudioProfileSync.Payload {
        let profile = try validatedProfile(configuration)
        let payload = try StudioProfileSync.Payload(profile: profile)
        try Task.checkCancellation()
        if try readBehaviors() != configuration {
            // Persist generated defaults so their binding IDs remain stable on the next launch.
            try encode(configuration, at: behaviorURL())
        }
        return payload
    }

    private func validatedProfile(_ configuration: StudioBehaviorConfiguration) throws -> StudioCharacterProfile {
        try Task.checkCancellation()
        let entries = try entries()
        let available = Set(entries.map(\.id))
        try configuration.validate(resourceIDs: available)
        let portable = configurationForExport(configuration, entries: entries)
        try portable.validate(resourceIDs: available)
        let ids = portable.resourceIDs.sorted { $0.uuidString < $1.uuidString }
        guard ids.count <= 128 else { throw StudioBehaviorFailure.profileLimit }
        var pixelBudget = 96_000_000
        var pngBudget = ProfileLANWire.mediaLimit
        var frameBudget = 1024
        var actions: [StudioCharacterProfile.Action] = []
        for id in ids {
            let folder = try location(id)
            let manifest = try readManifest(at: folder)
            guard manifest.version == 1, manifest.characterID == character, manifest.actionID == id,
                  manifest.name.utf8.count <= 1_024,
                  (0...1).contains(manifest.anchorX), (0...1).contains(manifest.anchorY),
                  !manifest.frames.isEmpty, Set(manifest.frames.map(\.id)).count == manifest.frames.count
            else { throw StudioBehaviorFailure.invalid }
            guard (1...4096).contains(manifest.canvasWidth), (1...4096).contains(manifest.canvasHeight),
                  manifest.frames.count <= min(512, frameBudget) else { throw StudioBehaviorFailure.profileLimit }
            let framePixels = manifest.canvasWidth * manifest.canvasHeight
            guard framePixels <= 8_000_000, framePixels <= pixelBudget / manifest.frames.count
            else { throw StudioBehaviorFailure.profileLimit }
            frameBudget -= manifest.frames.count
            pixelBudget -= framePixels * manifest.frames.count

            let frames = try manifest.frames.enumerated().map { index, frame in
                try Task.checkCancellation()
                guard frame.file == StudioManifest.filename(index),
                      ((1.0 / 60)...10).contains(frame.duration) else { throw StudioBehaviorFailure.invalid }
                let url = frameURL(frame.file, in: folder)
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size > 0
                else { throw StudioBehaviorFailure.invalid }
                guard size <= pngBudget else { throw StudioBehaviorFailure.profileLimit }
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count <= pngBudget else { throw StudioBehaviorFailure.profileLimit }
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetType(source) == UTType.png.identifier as CFString,
                      CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                      (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == manifest.canvasWidth,
                      (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue == manifest.canvasHeight
                else { throw StudioBehaviorFailure.invalid }
                pngBudget -= data.count
                return StudioCharacterProfile.Action.PNG(file: frame.file, png: data)
            }
            actions.append(.init(manifest: manifest, frames: frames))
        }

        return StudioCharacterProfile(configuration: portable, actions: actions)
    }

    private func profileData(_ configuration: StudioBehaviorConfiguration) throws -> Data {
        let data = try ProfileLANWire.encode(validatedProfile(configuration))
        guard data.count <= ProfileSyncWire.byteLimit else { throw StudioBehaviorFailure.profileLimit }
        return data
    }

    func exportProfile(_ configuration: StudioBehaviorConfiguration, to parent: URL) throws -> URL {
        let accessing = parent.startAccessingSecurityScopedResource()
        defer { if accessing { parent.stopAccessingSecurityScopedResource() } }
        let data = try profileData(configuration)
        let staging = parent.appending(path: ".tonari-" + UUID().uuidString)
        defer { try? manager.removeItem(at: staging) }
        try data.write(to: staging)
        for index in 1...1000 {
            let name = index == 1 ? "Tonari" : "Tonari-\(index)"
            let url = parent.appending(path: name + ".tonariprofile")
            if manager.fileExists(atPath: url.path) { continue }
            do {
                try manager.moveItem(at: staging, to: url)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw StudioBehaviorFailure.exportFailed
    }

    private func configurationForExport(
        _ configuration: StudioBehaviorConfiguration, entries: [StudioLibraryEntry]
    ) -> StudioBehaviorConfiguration {
        var overrides: [StudioBuiltinAction: UUID] = [:]
        for entry in entries {
            if let builtin = entry.builtinAction, overrides[builtin] == nil {
                overrides[builtin] = entry.id
            }
        }
        let edited = Set(overrides.keys)
        var portable = configuration
        for trigger in StudioTrigger.allCases {
            portable[trigger] = configuration[trigger].map { rule in
                guard let role = StudioBuiltinAction(assetID: rule.assetID) else { return rule }
                let source = role.animationSource(edited: edited)
                guard let overrideID = overrides[source] else { return rule }
                var exported = rule
                exported.assetID = overrideID.uuidString.lowercased()
                if role != source { exported.baseBuiltinAssetID = role.assetID }
                return exported
            }
        }
        return portable
    }

    func export(_ document: StudioDocument, sources: [UUID: StudioSource], to parent: URL, kind: StudioExport) async throws {
        defer { Task { await renderer.discardCache() } }
        let accessing = parent.startAccessingSecurityScopedResource()
        defer { if accessing { parent.stopAccessingSecurityScopedResource() } }
        let name = document.name
            .components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let base = name.isEmpty ? "Tonari" : String(name.prefix(32))
        let suffix = kind == .package ? ".tonariaction" : "-frames"
        let destination = parent.appending(path: base + suffix, directoryHint: .isDirectory)
        guard !manager.fileExists(atPath: destination.path) else { throw StudioFailure.occupied }
        let staging = parent.appending(path: ".tonari-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: staging) }
        let frames = kind == .package ? staging.appending(path: "Frames", directoryHint: .isDirectory) : staging
        let manifest = try await renderer.writeFrames(document, sources: sources, to: frames, applyPlaybackToPNGs: kind == .frames)
        if kind == .package { try encode(manifest, at: staging.appending(path: "manifest.json")) }
        try manager.moveItem(at: staging, to: destination)
    }

    private func actionsDirectory() throws -> URL {
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: true)
        let root = support.appending(path: "Tonari Studio/Characters/" + character + "/Actions", directoryHint: .isDirectory)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func location(_ id: UUID) throws -> URL {
        try actionsDirectory().appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func behaviorURL() throws -> URL {
        try actionsDirectory().deletingLastPathComponent().appending(path: "behaviors.json")
    }

    private func readManifest(at folder: URL) throws -> StudioManifest {
        try JSONDecoder().decode(StudioManifest.self, from: Data(contentsOf: folder.appending(path: "manifest.json")))
    }

    private func frameURL(_ file: String, in folder: URL) -> URL {
        folder.appending(path: "Frames").appending(component: file)
    }

    private func sourceURL(_ id: UUID, in folder: URL) -> URL {
        folder.appending(path: "Sources").appending(path: id.uuidString + ".source")
    }

    private func readDocument(at url: URL) throws -> StudioDocument {
        let document = try JSONDecoder().decode(StudioDocument.self, from: Data(contentsOf: url.appending(path: "project.json")))
        guard document.version == 1, document.characterID == character else { throw StudioFailure.library }
        return document
    }

    private func encode<T: Encodable>(_ value: T, at url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}
