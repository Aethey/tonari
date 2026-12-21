import CoreGraphics
import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

actor CharacterProfileLibrary {
    private struct Package: Decodable {
        struct Action: Decodable {
            struct Frame: Decodable {
                let file: String
                let png: Data
            }

            let manifest: CharacterActionManifest
            let frames: [Frame]

            private enum CodingKeys: String, CodingKey { case manifest, frames }

            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                manifest = try fields.decode(CharacterActionManifest.self, forKey: .manifest)
                var list = try fields.nestedUnkeyedContainer(forKey: .frames)
                frames = try list.decodeProfileItems(Frame.self, limit: manifest.frames.count)
                guard frames.count == manifest.frames.count else { throw CharacterProfileError.invalid }
            }
        }

        let version: Int
        let characterID: String
        let bindings: [String: [CharacterProfileBinding]]
        let actions: [Action]
        let usageAnimationsConfigured: Bool?

        private enum CodingKeys: String, CodingKey { case version, characterID, bindings, actions, usageAnimationsConfigured }
        private struct TriggerKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            version = try fields.decode(Int.self, forKey: .version)
            guard version == 1 else { throw CharacterProfileError.version }
            characterID = try fields.decode(String.self, forKey: .characterID)
            guard characterID == "tonari" else { throw CharacterProfileError.invalid }
            usageAnimationsConfigured = try fields.decodeIfPresent(Bool.self, forKey: .usageAnimationsConfigured)

            let table = try fields.nestedContainer(keyedBy: TriggerKey.self, forKey: .bindings)
            var groups: [String: [CharacterProfileBinding]] = [:]
            var remaining = 256
            for key in table.allKeys {
                guard CharacterTrigger(rawValue: key.stringValue) != nil else { throw CharacterProfileError.invalid }
                var list = try table.nestedUnkeyedContainer(forKey: key)
                let bindings = try list.decodeProfileItems(CharacterProfileBinding.self, limit: remaining)
                remaining -= bindings.count
                groups[key.stringValue] = bindings
            }
            bindings = groups
            var list = try fields.nestedUnkeyedContainer(forKey: .actions)
            actions = try list.decodeProfileItems(Action.self, limit: 128)
        }

        var catalog: CharacterProfileCatalog {
            CharacterProfileCatalog(version: version, characterID: characterID, bindings: bindings,
                                    actions: actions.map(\.manifest), usageAnimationsConfigured: usageAnimationsConfigured)
        }
    }

    private struct Receipt: Codable {
        let generation: UUID
        let catalog: CharacterProfileCatalog
    }

    private let files = FileManager.default

    struct LANBaseline: Sendable {
        let wire: ProfileLANWire.Baseline
        fileprivate let generation: UUID?
        fileprivate let catalog: CharacterProfileCatalog?
        fileprivate let sources: [String: LANBlob]
        fileprivate let cache: URL
    }

    fileprivate struct LANBlob: Sendable {
        let url: URL
        let size: Int
    }

    struct LANPlan: Sendable {
        fileprivate let baseline: LANBaseline
        fileprivate let catalog: CharacterProfileCatalog
        fileprivate let frameDigests: [UUID: [String]]
        fileprivate let dimensions: [String: CGSize]
        let blobs: [ProfileLANWire.Blob]
        let total: Int
    }

    func prepareLANBaseline() throws -> LANBaseline {
        let root = try libraryDirectory()
        let receipt = try? readReceipt(in: root)
        try receipt?.catalog.validate()
        let cache = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("CharacterSync", isDirectory: true)
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        trimLANCache(cache)
        var sources: [String: LANBlob] = [:]
        var cachedDigests: [String] = []
        for url in try files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            guard ProfileLANWire.isDigest(name), let (digest, size) = try? hashLANFile(url), digest == name else {
                try? files.removeItem(at: url)
                continue
            }
            sources[digest] = LANBlob(url: url, size: size)
            cachedDigests.append(digest)
        }
        var actions: [ProfileLANWire.ActionBaseline] = []
        var configurationDigest: String?
        var configurationHeaderDigest: String?
        var bindingDigests: [String: String]?
        if let receipt {
            let catalog = receipt.catalog
            let directory = generationDirectory(receipt.generation, in: root)
            let config = ProfileLANWire.Configuration(
                version: catalog.version, characterID: catalog.characterID, bindings: catalog.bindings,
                usageAnimationsConfigured: catalog.usageAnimationsConfigured
            )
            configurationDigest = ProfileLANWire.digest(try ProfileLANWire.encode(config))
            configurationHeaderDigest = try ProfileLANWire.configHeaderDigest(config)
            bindingDigests = try config.bindings.mapValues { ProfileLANWire.digest(try ProfileLANWire.encode($0)) }
            for manifest in catalog.actions {
                let folder = actionDirectory(manifest.actionID, in: directory)
                var digests: [String?] = []
                for frame in manifest.frames {
                    try Task.checkCancellation()
                    let url = folder.appendingPathComponent(frame.file)
                    if let (digest, size) = try? hashLANFile(url) {
                        sources[digest] = LANBlob(url: url, size: size)
                        digests.append(digest)
                    } else {
                        digests.append(nil)
                    }
                }
                actions.append(.init(id: manifest.actionID, name: manifest.name,
                                     manifestDigest: try ProfileLANWire.manifestDigest(manifest), frameDigests: digests))
            }
        }
        return LANBaseline(
            wire: .init(configurationDigest: configurationDigest, configurationHeaderDigest: configurationHeaderDigest,
                        bindingDigests: bindingDigests, actions: actions, cachedDigests: cachedDigests.sorted()),
            generation: receipt?.generation, catalog: receipt?.catalog, sources: sources, cache: cache
        )
    }

    func planLANInstallation(
        _ patch: ProfileLANWire.Patch, from baseline: LANBaseline
    ) throws -> LANPlan? {
        if patch.isEmpty {
            guard baseline.catalog != nil,
                  baseline.wire.actions.allSatisfy({ $0.frameDigests.allSatisfy { $0 != nil } })
            else { throw CharacterProfileError.integrity }
            return nil
        }
        guard patch.names.count <= 128, patch.manifests.count <= 128, patch.frames.count <= 128,
              patch.removed.count <= 128, patch.blobs.count <= 1_024,
              Set(patch.names.map(\.id)).count == patch.names.count,
              Set(patch.manifests.map(\.id)).count == patch.manifests.count,
              Set(patch.frames.map(\.id)).count == patch.frames.count,
              Set(patch.removed).count == patch.removed.count else { throw CharacterProfileError.invalid }
        let removed = Set(patch.removed)
        var manifests = Dictionary(uniqueKeysWithValues: (baseline.catalog?.actions ?? []).map { ($0.actionID, $0) })
        var digests = Dictionary(uniqueKeysWithValues: baseline.wire.actions.map { ($0.id, $0.frameDigests) })
        for id in removed {
            guard manifests.removeValue(forKey: id) != nil else { throw CharacterProfileError.invalid }
            digests.removeValue(forKey: id)
        }
        let decoder = JSONDecoder()
        for update in patch.manifests {
            let manifest = try decoder.decode(CharacterActionManifest.self, from: update.data)
            guard !removed.contains(update.id), manifest.actionID == update.id else { throw CharacterProfileError.invalid }
            manifests[update.id] = manifest
        }
        for rename in patch.names {
            guard var manifest = manifests[rename.id] else { throw CharacterProfileError.invalid }
            manifest.name = rename.name
            manifests[rename.id] = manifest
        }
        for item in patch.frames {
            guard let manifest = manifests[item.id], item.digests.count == manifest.frames.count,
                  item.digests.allSatisfy(ProfileLANWire.isDigest) else { throw CharacterProfileError.invalid }
            digests[item.id] = item.digests.map(Optional.some)
        }
        let triggers = Set(CharacterTrigger.allCases.map(\.rawValue))
        let removedGroups = Set(patch.removedBindings)
        guard removedGroups.count == patch.removedBindings.count,
              removedGroups.isSubset(of: triggers),
              patch.bindingUpdates.keys.allSatisfy(triggers.contains),
              removedGroups.isDisjoint(with: patch.bindingUpdates.keys),
              patch.configuration == nil || (removedGroups.isEmpty && patch.bindingUpdates.isEmpty)
        else { throw CharacterProfileError.invalid }
        let config: ProfileLANWire.Configuration<CharacterProfileBinding>
        if let data = patch.configuration {
            config = try decoder.decode(ProfileLANWire.Configuration<CharacterProfileBinding>.self, from: data)
        } else if let previous = baseline.catalog {
            var bindings = previous.bindings
            for trigger in removedGroups {
                guard bindings.removeValue(forKey: trigger) != nil else { throw CharacterProfileError.invalid }
            }
            for (trigger, data) in patch.bindingUpdates {
                guard data.count <= ProfileLANWire.jsonLimit else { throw CharacterProfileError.tooLarge }
                let rules = try decoder.decode([CharacterProfileBinding].self, from: data)
                guard rules.count <= 256 else { throw CharacterProfileError.tooLarge }
                bindings[trigger] = rules
            }
            config = .init(version: previous.version, characterID: previous.characterID, bindings: bindings,
                           usageAnimationsConfigured: previous.usageAnimationsConfigured)
        } else {
            throw CharacterProfileError.invalid
        }
        let catalog = CharacterProfileCatalog(
            version: config.version, characterID: config.characterID, bindings: config.bindings,
            actions: manifests.values.sorted { $0.actionID.uuidString < $1.actionID.uuidString },
            usageAnimationsConfigured: config.usageAnimationsConfigured
        )
        try catalog.validate()
        var frameDigests: [UUID: [String]] = [:]
        var dimensions: [String: CGSize] = [:]
        for action in catalog.actions {
            let values = digests[action.actionID]?.compactMap { $0 } ?? []
            guard values.count == action.frames.count else { throw CharacterProfileError.integrity }
            let size = CGSize(width: action.canvasWidth, height: action.canvasHeight)
            for digest in values {
                if let previous = dimensions[digest], previous != size { throw CharacterProfileError.invalidImage }
                dimensions[digest] = size
            }
            frameDigests[action.actionID] = values
        }
        var sizes: [String: Int] = [:]
        var total = 0
        for blob in patch.blobs {
            guard dimensions[blob.digest] != nil, sizes[blob.digest] == nil, blob.size > 0
            else { throw CharacterProfileError.invalid }
            guard blob.size <= ProfileLANWire.mediaLimit - total else { throw CharacterProfileError.tooLarge }
            sizes[blob.digest] = blob.size
            total += blob.size
        }
        var budget = ProfileLANWire.mediaLimit
        for digest in frameDigests.values.joined() {
            guard let bytes = sizes[digest] ?? baseline.sources[digest]?.size else { throw CharacterProfileError.integrity }
            guard bytes <= budget else { throw CharacterProfileError.tooLarge }
            budget -= bytes
        }
        return LANPlan(baseline: baseline, catalog: catalog, frameDigests: frameDigests,
                       dimensions: dimensions, blobs: patch.blobs, total: total)
    }

    func applyLANInstallation(
        _ plan: LANPlan, through channel: ProfileLANChannel,
        progress: @MainActor @Sendable (Int, Int) -> Void, applying: @MainActor @Sendable () -> Void
    ) async throws -> CharacterProfileInstallation {
        let cache = plan.baseline.cache
        defer { trimLANCache(cache) }
        var sources = plan.baseline.sources
        var received = 0
        for blob in plan.blobs {
            try Task.checkCancellation()
            guard let size = plan.dimensions[blob.digest] else { throw CharacterProfileError.invalid }
            let url = try await receiveLANBlob(blob, expected: size, into: cache, through: channel) { bytes in
                await progress(received + bytes, plan.total)
            }
            received += blob.size
            sources[blob.digest] = LANBlob(url: url, size: blob.size)
        }
        await applying()
        try Task.checkCancellation()
        let root = try libraryDirectory()
        let current = try? readReceipt(in: root).generation
        guard current == plan.baseline.generation else { throw CharacterProfileError.integrity }
        let generation = UUID()
        let target = generationDirectory(generation, in: root)
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        var committed = false
        defer { if !committed { try? files.removeItem(at: target) } }
        var verified = Set(plan.blobs.map(\.digest))
        for action in plan.catalog.actions {
            let folder = actionDirectory(action.actionID, in: target)
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            guard let digests = plan.frameDigests[action.actionID] else { throw CharacterProfileError.integrity }
            for (frame, digest) in zip(action.frames, digests) {
                try Task.checkCancellation()
                guard let source = sources[digest] else { throw CharacterProfileError.integrity }
                if verified.insert(digest).inserted {
                    try autoreleasepool {
                        let bytes = try Self.readBounded(source.url)
                        guard ProfileLANWire.digest(bytes) == digest else { throw CharacterProfileError.integrity }
                        try validatePNG(bytes, width: action.canvasWidth, height: action.canvasHeight)
                    }
                }
                let destination = folder.appendingPathComponent(frame.file)
                do { try files.linkItem(at: source.url, to: destination) }
                catch { try files.copyItem(at: source.url, to: destination) }
            }
        }
        try Task.checkCancellation()
        let receipt = Receipt(generation: generation, catalog: plan.catalog)
        try JSONEncoder().encode(receipt).write(to: receiptURL(in: root), options: .atomic)
        committed = true
        prune(in: root, keeping: Set([generation, current].compactMap { $0 }))
        return CharacterProfileInstallation(catalog: plan.catalog, directory: target)
    }

    private func receiveLANBlob(
        _ blob: ProfileLANWire.Blob, expected: CGSize, into cache: URL, through channel: ProfileLANChannel,
        progress: (Int) async -> Void
    ) async throws -> URL {
        let staging = cache.appendingPathComponent(UUID().uuidString + ".partial")
        defer { try? files.removeItem(at: staging) }
        try Data().write(to: staging, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: staging)
        defer { try? handle.close() }
        var hasher = SHA256()
        var received = 0
        while received < blob.size {
            try Task.checkCancellation()
            let chunk = try await channel.read(maximum: min(ProfileLANWire.blobChunkSize, blob.size - received))
            guard !chunk.isEmpty, chunk.count <= blob.size - received else { throw CharacterProfileError.integrity }
            try handle.write(contentsOf: chunk)
            hasher.update(data: chunk)
            received += chunk.count
            await progress(received)
        }
        try handle.close()
        guard hex(hasher.finalize()) == blob.digest else { throw CharacterProfileError.integrity }
        try autoreleasepool {
            try validatePNG(Self.readBounded(staging), width: Int(expected.width), height: Int(expected.height))
        }
        let destination = cache.appendingPathComponent(blob.digest)
        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        try files.moveItem(at: staging, to: destination)
        return destination
    }

    private func hashLANFile(_ url: URL) throws -> (String, Int) {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0,
              size <= ProfileSyncWire.byteLimit else { throw CharacterProfileError.invalidImage }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var read = 0
        while let bytes = try handle.read(upToCount: 256 * 1_024), !bytes.isEmpty {
            try Task.checkCancellation()
            read += bytes.count
            guard read <= size else { throw CharacterProfileError.integrity }
            hasher.update(data: bytes)
        }
        guard read == size else { throw CharacterProfileError.integrity }
        return (hex(hasher.finalize()), size)
    }

    private func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    private func trimLANCache(_ cache: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? files.contentsOfDirectory(at: cache, includingPropertiesForKeys: Array(keys)) else { return }
        let entries = urls.compactMap { url -> (URL, Int, Date)? in
            guard ProfileLANWire.isDigest(url.lastPathComponent),
                  let info = try? url.resourceValues(forKeys: keys), let size = info.fileSize else {
                try? files.removeItem(at: url)
                return nil
            }
            return (url, size, info.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 > $1.2 }
        var budget = ProfileSyncWire.byteLimit
        for (index, entry) in entries.enumerated() {
            if index < 1_024, entry.1 <= budget { budget -= entry.1 }
            else { try? files.removeItem(at: entry.0) }
        }
    }

    func restore() throws -> CharacterProfileInstallation? {
        let root = try libraryDirectory()
        guard files.fileExists(atPath: receiptURL(in: root).path) else { return nil }
        let receipt = try readReceipt(in: root)
        try receipt.catalog.validate()
        let directory = generationDirectory(receipt.generation, in: root)
        for manifest in receipt.catalog.actions {
            let action = actionDirectory(manifest.actionID, in: directory)
            for frame in manifest.frames {
                guard files.fileExists(atPath: action.appendingPathComponent(frame.file).path) else {
                    throw CharacterProfileError.invalidImage
                }
            }
        }
        prune(in: root, keeping: [receipt.generation])
        return CharacterProfileInstallation(catalog: receipt.catalog, directory: directory)
    }

    func install(from source: URL) throws -> CharacterProfileInstallation {
        try install(bytes: coordinatedRead(from: source))
    }

    private func install(bytes: Data) throws -> CharacterProfileInstallation {
        try Task.checkCancellation()
        let package: Package
        do {
            guard String(data: bytes, encoding: .utf8) != nil else { throw CharacterProfileError.invalid }
            package = try JSONDecoder().decode(Package.self, from: bytes)
        } catch let error as CharacterProfileError {
            throw error
        } catch {
            throw CharacterProfileError.invalid
        }

        let catalog = package.catalog
        try catalog.validate()
        try Task.checkCancellation()
        do {
            let root = try libraryDirectory()
            let previous = try? readReceipt(in: root).generation
            let generation = UUID()
            let target = generationDirectory(generation, in: root)
            try files.createDirectory(at: target, withIntermediateDirectories: true)
            var committed = false
            defer { if !committed { try? files.removeItem(at: target) } }
            for action in package.actions {
                try Task.checkCancellation()
                try write(action, in: target)
            }
            try Task.checkCancellation()
            let receipt = Receipt(generation: generation, catalog: catalog)
            try JSONEncoder().encode(receipt).write(to: receiptURL(in: root), options: .atomic)
            committed = true
            prune(in: root, keeping: Set([generation, previous].compactMap { $0 }))
            return CharacterProfileInstallation(catalog: catalog, directory: target)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CharacterProfileError {
            throw error
        } catch {
            throw CharacterProfileError.save
        }
    }

    private func write(_ action: Package.Action, in root: URL) throws {
        let manifest = action.manifest
        guard action.frames.count == manifest.frames.count else { throw CharacterProfileError.invalid }
        let directory = actionDirectory(manifest.actionID, in: root)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        for (frame, file) in zip(manifest.frames, action.frames) {
            try Task.checkCancellation()
            guard file.file == frame.file else { throw CharacterProfileError.invalid }
            try autoreleasepool {
                try validatePNG(file.png, width: manifest.canvasWidth, height: manifest.canvasHeight)
                try file.png.write(to: directory.appendingPathComponent(frame.file))
            }
        }
    }

    private func validatePNG(_ bytes: Data, width: Int, height: Int) throws {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(bytes as CFData, options),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == width,
              (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue == height,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == width, image.height == height, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw CharacterProfileError.invalidImage }
    }

    private func coordinatedRead(from source: URL) throws -> Data {
        guard source.pathExtension.lowercased() == "tonariprofile" else { throw CharacterProfileError.invalid }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordinatorError: NSError?
        var result: Result<Data, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinatorError) { url in
            result = Result { try Self.readBounded(url) }
        }
        guard coordinatorError == nil, let result else { throw CharacterProfileError.read }
        do {
            return try result.get()
        } catch let error as CharacterProfileError {
            throw error
        } catch {
            throw CharacterProfileError.read
        }
    }

    private static func readBounded(_ url: URL) throws -> Data {
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard attributes.isRegularFile == true else { throw CharacterProfileError.read }
        let limit = CharacterProfileCatalog.byteLimit
        if let size = attributes.fileSize, size > limit { throw CharacterProfileError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw CharacterProfileError.tooLarge }
        return data
    }

    private func libraryDirectory() throws -> URL {
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("CharacterProfiles", isDirectory: true)
    }

    private func readReceipt(in root: URL) throws -> Receipt {
        try JSONDecoder().decode(Receipt.self, from: Self.readBounded(receiptURL(in: root)))
    }

    private func receiptURL(in root: URL) -> URL { root.appendingPathComponent("Current.json") }

    private func generationDirectory(_ id: UUID, in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private func actionDirectory(_ id: UUID, in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private func prune(in root: URL, keeping generations: Set<UUID>) {
        guard let urls = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for url in urls {
            guard let generation = UUID(uuidString: url.lastPathComponent), !generations.contains(generation),
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            try? files.removeItem(at: url)
        }
    }
}

actor ImportedCharacterFrameCache {
    static let shared = ImportedCharacterFrameCache()
    private let images = NSCache<NSURL, CGImage>()

    init() {
        images.totalCostLimit = 24 * 1024 * 1024
        images.countLimit = 64
    }

    func image(at url: URL) -> CGImage? {
        if let image = images.object(forKey: url as NSURL) { return image }
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 768,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        images.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        return image
    }
}
