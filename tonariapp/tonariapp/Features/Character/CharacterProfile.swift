import Foundation

nonisolated enum CharacterTrigger: String, CaseIterable, Sendable {
    case workStarted, received, working, thinking, coding, searching, testing, reviewing
    case waiting, completed, error, idle, idleRandom
    case idleUsageLow, usageExhausted, idleUsageRecovering
}

nonisolated struct CharacterProfileBinding: Codable, Sendable {
    let id: UUID
    let name: String
    let assetID: String
    let weight: Int
    let baseBuiltinAssetID: String?
}

nonisolated struct CharacterActionManifest: Codable, Sendable {
    enum Playback: String, Codable, Sendable { case loop, once, holdLast }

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
    let playback: Playback
    let reverse: Bool
    let mirrorHorizontally: Bool
    let frames: [Frame]

    private enum CodingKeys: String, CodingKey {
        case version, actionID, characterID, name, baseBuiltinAssetID, canvasWidth, canvasHeight, anchorX, anchorY
        case playback, reverse, mirrorHorizontally, frames
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        characterID = try fields.decode(String.self, forKey: .characterID)
        guard version == 1, characterID == "tonari" else { throw CharacterProfileError.invalid }
        actionID = try fields.decode(UUID.self, forKey: .actionID)
        name = try fields.decode(String.self, forKey: .name)
        baseBuiltinAssetID = try fields.decodeIfPresent(String.self, forKey: .baseBuiltinAssetID)
        if let baseBuiltinAssetID, CharacterAction.profileBuiltin(baseBuiltinAssetID) == nil {
            throw CharacterProfileError.invalid
        }
        canvasWidth = try fields.decode(Int.self, forKey: .canvasWidth)
        canvasHeight = try fields.decode(Int.self, forKey: .canvasHeight)
        anchorX = try fields.decode(Double.self, forKey: .anchorX)
        anchorY = try fields.decode(Double.self, forKey: .anchorY)
        playback = try fields.decode(Playback.self, forKey: .playback)
        reverse = try fields.decode(Bool.self, forKey: .reverse)
        mirrorHorizontally = try fields.decode(Bool.self, forKey: .mirrorHorizontally)
        var list = try fields.nestedUnkeyedContainer(forKey: .frames)
        frames = try list.decodeProfileItems(Frame.self, limit: 512)
    }
}

extension UnkeyedDecodingContainer {
    mutating nonisolated func decodeProfileItems<Item: Decodable>(_ item: Item.Type, limit: Int) throws -> [Item] {
        guard (count ?? 0) <= limit else { throw CharacterProfileError.tooLarge }
        var items: [Item] = []
        while !isAtEnd {
            guard items.count < limit else { throw CharacterProfileError.tooLarge }
            items.append(try decode(Item.self))
        }
        return items
    }
}

nonisolated struct CharacterProfileCatalog: Codable, Sendable {
    static let byteLimit = 64 * 1024 * 1024
    let version: Int
    let characterID: String
    let bindings: [String: [CharacterProfileBinding]]
    let actions: [CharacterActionManifest]
    let usageAnimationsConfigured: Bool?

    func rules(for trigger: CharacterTrigger) -> [CharacterProfileBinding]? {
        let rules = bindings[trigger.rawValue]
        guard usageAnimationsConfigured != true, let rules else { return rules }
        let previousDefaults: [String]
        switch trigger {
        case .idleUsageLow: previousDefaults = ["builtin:puzzled"]
        case .idleUsageRecovering: previousDefaults = ["builtin:greeting", "builtin:celebrate"]
        default: return rules
        }
        if rules.map(\.assetID) == previousDefaults,
           rules.allSatisfy({ $0.name.isEmpty && $0.weight == 1 && $0.baseBuiltinAssetID == nil }) {
            return []
        }
        return rules
    }

    func validate() throws {
        guard version == 1 else { throw CharacterProfileError.version }
        guard characterID == "tonari", actions.count <= 128 else { throw CharacterProfileError.invalid }
        var actionIDs: Set<String> = []
        var frameCount = 0
        var totalPixels = 0
        for manifest in actions {
            guard manifest.version == 1, manifest.characterID == characterID,
                  actionIDs.insert(manifest.actionID.uuidString.lowercased()).inserted,
                  manifest.name.utf8.count <= 1_024,
                  (1...4_096).contains(manifest.canvasWidth), (1...4_096).contains(manifest.canvasHeight),
                  (0...1).contains(manifest.anchorX), (0...1).contains(manifest.anchorY),
                  (1...512).contains(manifest.frames.count) else { throw CharacterProfileError.invalid }
            let pixels = manifest.canvasWidth * manifest.canvasHeight
            frameCount += manifest.frames.count
            totalPixels += pixels * manifest.frames.count
            guard pixels <= 8_000_000, frameCount <= 1_024, totalPixels <= 96_000_000 else {
                throw CharacterProfileError.tooLarge
            }
            var frameIDs: Set<UUID> = []
            for (index, frame) in manifest.frames.enumerated() {
                guard frame.file == String(format: "frame-%03d.png", index),
                      frameIDs.insert(frame.id).inserted, (1.0 / 60...10).contains(frame.duration)
                else { throw CharacterProfileError.invalid }
            }
        }
        var bindingIDs: Set<UUID> = []
        for (trigger, group) in bindings {
            guard CharacterTrigger(rawValue: trigger) != nil else { throw CharacterProfileError.invalid }
            for rule in group {
                guard bindingIDs.insert(rule.id).inserted, bindingIDs.count <= 256,
                      rule.name.count <= 80, rule.name.utf8.count <= 1_024, (0...100).contains(rule.weight),
                      CharacterAction.profileBuiltin(rule.assetID) != nil || actionIDs.contains(rule.assetID),
                      rule.baseBuiltinAssetID.map({ CharacterAction.profileBuiltin($0) != nil
                          && actionIDs.contains(rule.assetID) }) ?? true
                else { throw CharacterProfileError.invalid }
            }
        }
    }
}

nonisolated struct CharacterProfileInstallation: Sendable {
    enum Asset: Sendable {
        case builtin(CharacterAction)
        case imported(ImportedCharacterAnimation, sceneAction: CharacterAction?)
    }

    let catalog: CharacterProfileCatalog
    private let customAnimations: [String: ImportedCharacterAnimation]

    init(catalog: CharacterProfileCatalog, directory: URL) {
        self.catalog = catalog
        self.customAnimations = Dictionary(uniqueKeysWithValues: catalog.actions.map { manifest in
            let id = manifest.actionID.uuidString.lowercased()
            return (id, ImportedCharacterAnimation(manifest: manifest, directory: directory.appendingPathComponent(id)))
        })
    }

    func choose(_ trigger: CharacterTrigger) -> Asset? {
        guard let group = catalog.rules(for: trigger) else { return nil }
        let total = group.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var ticket = Int.random(in: 0..<total)
        for rule in group where rule.weight > 0 {
            if ticket < rule.weight {
                if let builtIn = CharacterAction.profileBuiltin(rule.assetID) { return .builtin(builtIn) }
                return customAnimations[rule.assetID].map { animation in
                    .imported(animation, sceneAction: rule.baseBuiltinAssetID.flatMap(CharacterAction.profileBuiltin))
                }
            }
            ticket -= rule.weight
        }
        return nil
    }

    func hasRules(for trigger: CharacterTrigger) -> Bool {
        catalog.bindings[trigger.rawValue] != nil
    }

    var usesIdleRules: Bool { catalog.bindings[CharacterTrigger.idleRandom.rawValue] != nil }
    var allowsRandomIdle: Bool {
        catalog.bindings[CharacterTrigger.idleRandom.rawValue]?.contains { $0.weight > 0 } ?? true
    }
}

nonisolated struct ImportedCharacterAnimation: Equatable, Sendable {
    private struct Frame: Sendable {
        let url: URL
        let endsAt: TimeInterval
    }

    let directory: URL
    let manifest: CharacterActionManifest
    private let frames: [Frame]
    let duration: TimeInterval
    let frameInterval: TimeInterval

    init(manifest: CharacterActionManifest, directory: URL) {
        self.manifest = manifest
        self.directory = directory
        let ordered = manifest.reverse ? Array(manifest.frames.reversed()) : manifest.frames
        var end: TimeInterval = 0
        frames = ordered.map { frame in
            end += frame.duration
            return Frame(url: directory.appendingPathComponent(frame.file), endsAt: end)
        }
        duration = end
        frameInterval = ordered.map(\.duration).min() ?? 1
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.directory == rhs.directory }

    func frame(at elapsed: TimeInterval, reduced: Bool = false) -> URL? {
        if reduced { return (manifest.playback == .holdLast ? frames.last : frames.first)?.url }
        let step: TimeInterval
        switch manifest.playback {
        case .loop: step = duration > 0 ? elapsed.truncatingRemainder(dividingBy: duration) : 0
        case .once:
            if elapsed >= duration { return frames.first?.url }
            step = elapsed
        case .holdLast:
            if elapsed >= duration { return frames.last?.url }
            step = elapsed
        }
        return frames.first { $0.endsAt > step }?.url ?? frames.last?.url
    }
}

nonisolated enum CharacterProfileError: Error, Sendable {
    case version, invalid, invalidImage, tooLarge, read, save, integrity

    var messageKey: String {
        switch self {
        case .version: "profile.errorVersion"
        case .invalid, .integrity: "profile.errorInvalid"
        case .invalidImage: "profile.errorImage"
        case .tooLarge: "profile.errorSize"
        case .read: "profile.errorRead"
        case .save: "profile.errorSave"
        }
    }
}
