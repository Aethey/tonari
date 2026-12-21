import Foundation

extension StudioProfileSync {
    nonisolated struct Payload: Sendable {
        private struct Action: Sendable {
            let id: UUID
            let name: String
            let manifest: Data
            let manifestDigest: String
            let frames: [String]
        }

        private let configuration: Data
        private let configurationDigest: String
        private let configurationHeaderDigest: String
        private let bindings: [String: Data]
        private let actions: [Action]
        let media: [String: Data]

        init(profile: StudioCharacterProfile) throws {
            let config = ProfileLANWire.Configuration(
                version: profile.version, characterID: profile.characterID, bindings: profile.bindings,
                usageAnimationsConfigured: profile.usageAnimationsConfigured
            )
            configuration = try ProfileLANWire.encode(config)
            configurationDigest = ProfileLANWire.digest(configuration)
            configurationHeaderDigest = try ProfileLANWire.configHeaderDigest(config)
            bindings = try config.bindings.mapValues { try ProfileLANWire.encode($0) }
            var media: [String: Data] = [:]
            actions = try profile.actions.map { action in
                let frames = try action.frames.map { frame in
                    try Task.checkCancellation()
                    let digest = ProfileLANWire.digest(frame.png)
                    media[digest] = frame.png
                    return digest
                }
                return try Action(id: action.manifest.actionID, name: action.manifest.name,
                                  manifest: ProfileLANWire.encode(action.manifest),
                                  manifestDigest: ProfileLANWire.manifestDigest(action.manifest), frames: frames)
            }
            self.media = media
        }

        func patch(for baseline: ProfileLANWire.Baseline) throws -> ProfileLANWire.Patch {
            guard baseline.actions.count <= 128, baseline.cachedDigests.count <= 1_024,
                  baseline.configurationDigest.map(ProfileLANWire.isDigest) ?? true,
                  baseline.configurationHeaderDigest.map(ProfileLANWire.isDigest) ?? true,
                  baseline.bindingDigests.map({ digests in
                      digests.count <= StudioTrigger.allCases.count && digests.allSatisfy {
                          StudioTrigger(rawValue: $0.key) != nil && ProfileLANWire.isDigest($0.value)
                      }
                  }) ?? true else {
                throw ProfileLANWire.Failure.invalid
            }
            var previous: [UUID: ProfileLANWire.ActionBaseline] = [:]
            var available = Set(baseline.cachedDigests)
            var frameCount = 0
            for action in baseline.actions {
                frameCount += action.frameDigests.count
                guard previous.updateValue(action, forKey: action.id) == nil, frameCount <= 1_024,
                      action.name.utf8.count <= 1_024, ProfileLANWire.isDigest(action.manifestDigest) else {
                    throw ProfileLANWire.Failure.invalid
                }
                available.formUnion(action.frameDigests.compactMap { $0 })
            }
            guard available.allSatisfy(ProfileLANWire.isDigest) else { throw ProfileLANWire.Failure.invalid }

            var names: [ProfileLANWire.Name] = []
            var manifests: [ProfileLANWire.Manifest] = []
            var frames: [ProfileLANWire.Frames] = []
            var blobs: [ProfileLANWire.Blob] = []
            for action in actions {
                let old = previous.removeValue(forKey: action.id)
                if old?.manifestDigest != action.manifestDigest {
                    manifests.append(.init(id: action.id, data: action.manifest))
                } else if old?.name != action.name {
                    names.append(.init(id: action.id, name: action.name))
                }
                if old?.frameDigests != action.frames.map(Optional.some) {
                    frames.append(.init(id: action.id, digests: action.frames))
                }
                for digest in action.frames where available.insert(digest).inserted {
                    guard let data = media[digest] else { throw ProfileLANWire.Failure.invalid }
                    blobs.append(.init(digest: digest, size: data.count))
                }
            }

            let configChanged = baseline.configurationDigest != configurationDigest
            var replacement: Data?
            var bindingUpdates: [String: Data] = [:]
            var removedBindings: [String] = []
            if configChanged {
                if let previousBindings = baseline.bindingDigests,
                   baseline.configurationHeaderDigest == configurationHeaderDigest {
                    bindingUpdates = bindings.filter { previousBindings[$0.key] != ProfileLANWire.digest($0.value) }
                    removedBindings = previousBindings.keys.filter { bindings[$0] == nil }.sorted()
                } else {
                    replacement = configuration
                }
            }
            return ProfileLANWire.Patch(
                configuration: replacement, bindingUpdates: bindingUpdates, removedBindings: removedBindings,
                names: names, manifests: manifests, frames: frames,
                removed: previous.keys.sorted { $0.uuidString < $1.uuidString }, blobs: blobs
            )
        }
    }
}
