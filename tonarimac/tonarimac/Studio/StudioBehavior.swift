import CoreGraphics
import Foundation

nonisolated enum StudioTrigger: String, CaseIterable, Sendable {
    case workStarted, received, working, thinking, coding, searching, testing, reviewing, waiting, completed, error
    case idle, idleRandom
    case idleUsageLow, usageExhausted, idleUsageRecovering

    var icon: String {
        switch self {
        case .workStarted: "bolt"
        case .received: "text.bubble"
        case .working, .coding: "laptopcomputer"
        case .thinking: "lightbulb"
        case .searching: "magnifyingglass"
        case .testing: "checkmark.seal"
        case .reviewing: "doc.text"
        case .waiting: "hand.raised"
        case .completed: "checkmark.circle"
        case .error: "exclamationmark.triangle"
        case .idle: "cup.and.saucer"
        case .idleRandom: "shuffle"
        case .idleUsageLow: "battery.25percent"
        case .usageExhausted: "battery.0percent"
        case .idleUsageRecovering: "clock.arrow.circlepath"
        }
    }

    var defaults: [StudioBuiltinAction] {
        switch self {
        case .workStarted: []
        case .received: [.deskPause]
        case .working: [.work]
        case .thinking: [.focus]
        case .coding: [.typing]
        case .searching: [.lookup]
        case .testing: [.inspect]
        case .reviewing: [.proofread]
        case .waiting: [.callOut]
        case .completed: [.celebrate]
        case .error: [.puzzled]
        case .idle: [.daydream]
        case .idleRandom: [.daydream, .coffee, .reading, .listeningToMusic, .walking, .sleeping, .greeting, .atEase]
        case .idleUsageLow, .usageExhausted, .idleUsageRecovering: []
        }
    }
}

nonisolated enum StudioBuiltinAction: String, Codable, CaseIterable, Sendable {
    case daydream, coffee, reading, listeningToMusic, walking, sleeping, greeting, atEase
    case work, deskPause, focus, typing, lookup, inspect, proofread, callOut, celebrate, puzzled

    var assetID: String { "builtin:" + rawValue }

    init?(assetID: String) {
        guard assetID.hasPrefix("builtin:") else { return nil }
        self.init(rawValue: String(assetID.dropFirst(8)))
    }

    var frameSet: Self {
        switch self {
        case .deskPause: .daydream
        case .reading: .focus
        case .typing, .lookup, .inspect, .proofread: .work
        case .greeting, .callOut: .walking
        case .celebrate: .atEase
        default: self
        }
    }

    func animationSource(edited: Set<Self>) -> Self {
        edited.contains(self) ? self : frameSet
    }
}

nonisolated struct StudioBehaviorRule: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var assetID: String
    var weight = 1
    var baseBuiltinAssetID: String?
}

nonisolated struct StudioBehaviorConfiguration: Codable, Equatable, Sendable {
    var version = 1
    var characterID = "tonari"
    var bindings: [String: [StudioBehaviorRule]]
    // Studio-only catalog metadata. A present empty group in bindings is portable.
    var removedDefaults: Set<StudioBuiltinAction>?
    var removedResources: Set<UUID>?
    var usageAnimationsConfigured: Bool? = true

    init(bindings: [String: [StudioBehaviorRule]]) { self.bindings = bindings }

    static var defaults: Self {
        var result = Self(bindings: [:])
        result.fillMissingGroups()
        return result
    }

    mutating func fillMissingGroups(edited: Set<StudioBuiltinAction> = []) {
        for trigger in StudioTrigger.allCases where bindings[trigger.rawValue] == nil {
            self[trigger] = defaultRules(for: trigger, edited: edited)
        }
    }

    func defaultRules(for trigger: StudioTrigger, edited: Set<StudioBuiltinAction>) -> [StudioBehaviorRule] {
        let rules = trigger.defaults.filter { hasAnimation(for: $0, edited: edited) }
            .map { StudioBehaviorRule(assetID: $0.assetID) }
        return Self.mergedBindings(rules, edited: edited)
    }

    mutating func mergeDuplicateBindings(edited: Set<StudioBuiltinAction>) {
        for trigger in StudioTrigger.allCases where bindings[trigger.rawValue] != nil {
            self[trigger] = Self.mergedBindings(self[trigger], edited: edited)
        }
    }

    private static func mergedBindings(_ rules: [StudioBehaviorRule], edited: Set<StudioBuiltinAction>) -> [StudioBehaviorRule] {
        var positions: [String: Int] = [:]
        var merged: [StudioBehaviorRule] = []
        for rule in rules {
            let id = StudioBuiltinAction(assetID: rule.assetID)?.animationSource(edited: edited).assetID ?? rule.assetID
            if let index = positions[id] {
                merged[index].weight += rule.weight
                if merged[index].name.isEmpty { merged[index].name = rule.name }
            } else {
                positions[id] = merged.count
                merged.append(rule)
            }
        }
        if let highest = merged.map(\.weight).max(), highest > 100 {
            // Keep the group in the existing portable weight range.
            for index in merged.indices where merged[index].weight > 0 {
                merged[index].weight = max(1, Int((Double(merged[index].weight) * 100 / Double(highest)).rounded()))
            }
        }
        return merged
    }

    mutating func removeObsoleteDefaults(edited: Set<StudioBuiltinAction>) {
        if usageAnimationsConfigured != true {
            removePreviousUsageDefault(.idleUsageLow, actions: [.puzzled], edited: edited)
            removePreviousUsageDefault(.idleUsageRecovering, actions: [.greeting, .celebrate], edited: edited)
            usageAnimationsConfigured = true
        }
        for trigger in StudioTrigger.allCases where bindings[trigger.rawValue] != nil {
            self[trigger] = self[trigger].filter { rule in
                guard let role = StudioBuiltinAction(assetID: rule.assetID) else { return true }
                return hasAnimation(for: role, edited: edited)
            }
        }
    }

    private func hasAnimation(for role: StudioBuiltinAction, edited: Set<StudioBuiltinAction>) -> Bool {
        removedDefaults?.contains(role) != true
            && removedDefaults?.contains(role.animationSource(edited: edited)) != true
    }

    private mutating func removePreviousUsageDefault(
        _ trigger: StudioTrigger, actions: [StudioBuiltinAction], edited: Set<StudioBuiltinAction>
    ) {
        guard self[trigger].map(\.assetID) == actions.map(\.assetID),
              self[trigger].allSatisfy({ $0.name.isEmpty && $0.weight == 1 }),
              edited.isDisjoint(with: actions) else { return }
        self[trigger] = []
    }

    mutating func removeAsset(_ ids: Set<String>, defaultAction: StudioBuiltinAction?) {
        if let defaultAction {
            removedDefaults = (removedDefaults ?? []).union([defaultAction])
        }
        let resources = ids.compactMap(UUID.init(uuidString:))
        if !resources.isEmpty {
            removedResources = (removedResources ?? []).union(resources)
        }
        for trigger in StudioTrigger.allCases where self[trigger].contains(where: { ids.contains($0.assetID) }) {
            self[trigger].removeAll { ids.contains($0.assetID) }
        }
    }

    subscript(_ trigger: StudioTrigger) -> [StudioBehaviorRule] {
        get { bindings[trigger.rawValue] ?? [] }
        set { bindings[trigger.rawValue] = newValue }
    }

    var resourceIDs: Set<UUID> {
        Set(bindings.values.flatMap { $0 }.compactMap { UUID(uuidString: $0.assetID) })
    }

    static let maximumRules = 256

    func validate(resourceIDs available: Set<UUID>) throws {
        let builtins = Set(StudioBuiltinAction.allCases.filter { removedDefaults?.contains($0) != true }.map(\.assetID))
        let knownTriggers = Set(StudioTrigger.allCases.map(\.rawValue))
        let rules = Array(bindings.values.joined())
        guard version == 1, characterID == "tonari",
              bindings.keys.allSatisfy(knownTriggers.contains),
              rules.count <= Self.maximumRules,
              Set(rules.map(\.id)).count == rules.count,
              rules.allSatisfy({
                  (0...100).contains($0.weight) && $0.name.count <= 80 && $0.name.utf8.count <= 1_024
                  && ($0.baseBuiltinAssetID.map { StudioBuiltinAction(assetID: $0) != nil } ?? true)
              })
        else { throw StudioBehaviorFailure.invalid }
        for rule in rules where !builtins.contains(rule.assetID) {
            guard let id = UUID(uuidString: rule.assetID), rule.assetID == id.uuidString.lowercased(),
                  removedResources?.contains(id) != true, available.contains(id) else { throw StudioBehaviorFailure.missingAction }
        }
    }
}

nonisolated struct StudioCharacterProfile: Encodable, Sendable {
    struct Action: Encodable, Sendable {
        struct PNG: Encodable, Sendable {
            let file: String
            let png: Data
        }

        let manifest: StudioManifest
        let frames: [PNG]
    }

    let version: Int
    let characterID: String
    let bindings: [String: [StudioBehaviorRule]]
    let actions: [Action]
    let usageAnimationsConfigured = true

    init(configuration: StudioBehaviorConfiguration, actions: [Action]) {
        self.version = configuration.version
        self.characterID = configuration.characterID
        self.bindings = configuration.bindings
        self.actions = actions
    }
}

nonisolated struct StudioResourceCard: Identifiable, Sendable {
    let entry: StudioLibraryEntry
    let thumbnail: CGImage?
    let motion: StudioActionMotion?
    let mirror: Bool
    let frameCount: Int
    let size: CGSize?
    var id: UUID { entry.id }
    var assetID: String { id.uuidString.lowercased() }
}

nonisolated enum StudioBehaviorFailure: Error, Sendable {
    case invalid, missingAction, deleteFailed, profileLimit, exportFailed

    var key: String {
        switch self {
        case .invalid: "behaviorInvalid"
        case .missingAction: "behaviorMissingAction"
        case .deleteFailed: "deleteFailed"
        case .profileLimit: "profileLimit"
        case .exportFailed: "profileExportFailed"
        }
    }
}
