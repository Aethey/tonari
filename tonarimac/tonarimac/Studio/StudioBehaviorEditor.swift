import Foundation
import Observation

@MainActor @Observable
final class StudioBehaviorEditor {
    private static let characterNameKey = "studio.characterDisplayName"

    private(set) var configuration = StudioBehaviorConfiguration(bindings: [:])
    private var saved = StudioBehaviorConfiguration(bindings: [:])
    private var resources: [StudioResourceCard] = []
    private(set) var loaded = false
    private(set) var busy = false
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var exportedURL: URL?
    private(set) var characterName = UserDefaults.standard.string(forKey: StudioBehaviorEditor.characterNameKey) ?? "GPT"
    @ObservationIgnored private let library: StudioLibrary

    init(library: StudioLibrary) { self.library = library }

    func renameCharacter(_ value: String) {
        let name = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty, name != characterName else { return }
        characterName = name
        UserDefaults.standard.set(name, forKey: Self.characterNameKey)
    }

    var dirty: Bool { configuration != saved }
    var hasRoomForRule: Bool { configuration.bindings.values.reduce(0) { $0 + $1.count } < StudioBehaviorConfiguration.maximumRules }
    var assets: [StudioActionAsset] {
        guard loaded else { return [] }
        return StudioActionAsset.catalog(resources: resources, removing: configuration.removedDefaults ?? [])
    }
    private var editedDefaults: Set<StudioBuiltinAction> { Set(resources.compactMap(\.entry.builtinAction)) }

    var boundAssetIDs: Set<String> {
        let edited = editedDefaults
        return Set(configuration.bindings.values.joined().compactMap { displayedID($0.assetID, edited: edited) })
    }

    func boundAssetIDs(for trigger: StudioTrigger, excluding ruleID: UUID? = nil) -> Set<String> {
        let edited = editedDefaults
        return Set(configuration[trigger].lazy.filter { $0.id != ruleID }
            .compactMap { self.displayedID($0.assetID, edited: edited) })
    }

    func asset(_ id: String) -> StudioActionAsset? {
        let displayID = displayedID(id, edited: editedDefaults)
        return assets.first { $0.id == displayID }
    }

    func displayedID(_ id: String) -> String? { displayedID(id, edited: editedDefaults) }

    private func displayedID(_ id: String, edited: Set<StudioBuiltinAction>) -> String? {
        guard let role = StudioBuiltinAction(assetID: id) else { return id }
        guard configuration.removedDefaults?.contains(role) != true else { return nil }
        return role.animationSource(edited: edited).assetID
    }

    func animationCounts(for trigger: StudioTrigger, availableIDs: Set<String>) -> (bound: Int, playable: Int) {
        let edited = editedDefaults
        let bound = configuration[trigger].filter { rule in
            displayedID(rule.assetID, edited: edited).map(availableIDs.contains) == true
        }
        return (bound.count, bound.filter { $0.weight > 0 }.count)
    }

    func refresh() async {
        do {
            let existing = loaded ? nil : try await library.behaviors()
            let cards = try await library.resourceBoard()
            guard !Task.isCancelled else { return }
            if let existing {
                configuration = existing
                saved = existing
            }
            resources = cards.filter { configuration.removedResources?.contains($0.id) != true }
            loaded = true
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "behaviorInvalid"
        }
    }

    func deletionImpact(of asset: StudioActionAsset) -> (unanimated: [StudioTrigger], unlinked: [StudioTrigger]) {
        let ids = Set([asset.id, asset.storedCard?.assetID].compactMap { $0 })
        let available = Set(assets.lazy.filter { $0.motion != nil }.map(\.id)).subtracting(ids)
        let edited = editedDefaults
        var unanimated: [StudioTrigger] = []
        var unlinked: [StudioTrigger] = []
        for trigger in StudioTrigger.allCases {
            let affected = [configuration[trigger], saved[trigger]].filter { group in
                group.contains { rule in
                    displayedID(rule.assetID, edited: edited).map(ids.contains) == true
                }
            }
            guard !affected.isEmpty else { continue }
            if affected.contains(where: { group in
                !group.contains { rule in
                    rule.weight > 0 && displayedID(rule.assetID, edited: edited).map(available.contains) == true
                }
            }) {
                unanimated.append(trigger)
            } else {
                unlinked.append(trigger)
            }
        }
        return (unanimated, unlinked)
    }

    func delete(_ asset: StudioActionAsset, then completion: @escaping @MainActor () -> Void) {
        perform {
            let (updated, removedIDs) = try await self.library.deleteAction(asset, updating: self.saved)
            self.saved = updated
            self.configuration.removeAsset(removedIDs, defaultAction: asset.defaultAction)
            self.resources.removeAll { removedIDs.contains($0.assetID) }
            self.notice = "deleted"
            completion()
        }
    }

    func add(_ trigger: StudioTrigger, assetID: String) -> UUID? {
        guard loaded, !busy, hasRoomForRule, let animation = asset(assetID), animation.motion != nil,
              !boundAssetIDs(for: trigger).contains(animation.id) else { return nil }
        let rule = StudioBehaviorRule(assetID: animation.id)
        configuration[trigger].append(rule)
        clearStatus()
        return rule.id
    }

    func replaceAnimation(_ trigger: StudioTrigger, ruleID: UUID, assetID: String) -> Bool {
        guard loaded, !busy, let animation = asset(assetID), animation.motion != nil,
              let index = configuration[trigger].firstIndex(where: { $0.id == ruleID }),
              displayedID(configuration[trigger][index].assetID) != animation.id,
              !boundAssetIDs(for: trigger, excluding: ruleID).contains(animation.id) else { return false }
        configuration[trigger][index].assetID = animation.id
        configuration[trigger][index].baseBuiltinAssetID = nil
        clearStatus()
        return true
    }

    func update<Value>(_ trigger: StudioTrigger, id: UUID, path: WritableKeyPath<StudioBehaviorRule, Value>, value: Value) {
        guard loaded, !busy, let index = configuration[trigger].firstIndex(where: { $0.id == id }) else { return }
        configuration[trigger][index][keyPath: path] = value
        clearStatus()
    }

    func remove(_ trigger: StudioTrigger, id: UUID) {
        guard loaded, !busy else { return }
        configuration[trigger].removeAll { $0.id == id }
        clearStatus()
    }

    func restore(_ trigger: StudioTrigger) {
        guard loaded, !busy else { return }
        let count = configuration.bindings.values.reduce(0) { $0 + $1.count }
        let defaults = configuration.defaultRules(for: trigger, edited: editedDefaults)
        guard count - configuration[trigger].count + defaults.count <= StudioBehaviorConfiguration.maximumRules else { return }
        configuration[trigger] = defaults
        clearStatus()
    }

    func save() {
        perform {
            try await self.library.saveBehaviors(self.configuration)
            self.saved = self.configuration
            self.notice = "behaviorSaved"
        }
    }

    func discardChanges() {
        guard loaded, !busy, dirty else { return }
        configuration = saved
        clearStatus()
    }

    func export(to folder: URL) {
        perform {
            if self.dirty {
                try await self.library.saveBehaviors(self.configuration)
                self.saved = self.configuration
            }
            do {
                self.exportedURL = try await self.library.exportProfile(self.saved, to: folder)
            } catch let failure as StudioBehaviorFailure {
                throw failure
            } catch {
                throw StudioBehaviorFailure.exportFailed
            }
        }
    }

    func prepareProfileSync() async throws -> StudioProfileSync.Payload {
        guard loaded, !busy else { throw StudioBehaviorFailure.invalid }
        busy = true
        clearStatus()
        defer { busy = false }
        let draft = configuration
        try Task.checkCancellation()
        if draft != saved {
            try await library.saveBehaviors(draft)
            saved = draft
        }
        return try await library.prepareProfileSync(draft)
    }

    func reportExportError() { error = "profileExportFailed" }

    private func clearStatus() {
        error = nil
        notice = nil
        exportedURL = nil
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard loaded, !busy else { return }
        busy = true
        clearStatus()
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { self.error = (error as? StudioBehaviorFailure)?.key ?? StudioBehaviorFailure.invalid.key }
        }
    }
}
