import Foundation
import Observation

nonisolated enum CharacterAction: String, Sendable {
    case offline, holdPosition, daydream, coffee, reading, listeningToMusic, walking, sleeping, wakingUp, greeting
    case focus, typing, lookup, inspect, proofread, work, deskPause, atEase
    case callOut, waitingForInput, celebrate, puzzled

    static let idleActions: [Self] = [.daydream, .coffee, .reading, .listeningToMusic, .walking, .sleeping, .greeting, .atEase]

    static func profileBuiltin(_ assetID: String) -> Self? {
        guard assetID.hasPrefix("builtin:"), let action = Self(rawValue: String(assetID.dropFirst(8))) else { return nil }
        switch action {
        case .daydream, .coffee, .reading, .listeningToMusic, .walking, .sleeping, .greeting, .atEase,
             .work, .deskPause, .focus, .typing, .lookup, .inspect, .proofread, .callOut, .celebrate, .puzzled:
            return action
        case .offline, .holdPosition, .wakingUp, .waitingForInput: return nil
        }
    }

    var isIdle: Bool { self == .wakingUp || Self.idleActions.contains(self) }

    var idleDuration: ClosedRange<Int> {
        switch self {
        case .sleeping: 18...26
        case .listeningToMusic: 12...18
        default: 10...16
        }
    }
}

enum CharacterCue: Equatable {
    case greeting, waiting, completed, error, usageLow, usageRecovering
}

@MainActor
@Observable
final class CharacterController {
    private struct State {
        let deviceID: String
        let sessionID: String?
        let startedAt: Date?
        let status: AgentStatus
        let isPreparing: Bool
        let hasActiveTasks: Bool

        var isIdle: Bool { status == .idle && !hasActiveTasks }
        var canShowExhaustedUsage: Bool { !hasActiveTasks && (status == .idle || status == .error) }

        var trigger: CharacterTrigger? {
            switch status {
            case .idle: .idle
            case .thinking: .thinking
            case .coding: .coding
            case .searching: .searching
            case .testing: .testing
            case .reviewing: .reviewing
            case .waiting: .waiting
            case .completed: .completed
            case .error: .error
            case .working: isPreparing ? .received : .working
            case .unknown: nil
            }
        }

        func action(announce: Bool) -> CharacterAction {
            switch status {
            case .idle: .daydream
            case .thinking: .focus
            case .coding: .typing
            case .searching: .lookup
            case .testing: .inspect
            case .reviewing: .proofread
            case .waiting: announce ? .callOut : .waitingForInput
            case .completed: announce ? .celebrate : .daydream
            case .error: announce ? .puzzled : .deskPause
            case .working: isPreparing ? .deskPause : .work
            case .unknown: .offline
            }
        }

        var cue: CharacterCue? {
            switch status {
            case .waiting: .waiting
            case .completed: .completed
            case .error: .error
            default: nil
            }
        }

        var canPlayWorkIntro: Bool { status.isInProgress && status != .waiting }
    }

    private(set) var action: CharacterAction = .offline
    private(set) var importedAnimation: ImportedCharacterAnimation?
    private(set) var cue: CharacterCue?
    private(set) var enteredAt = Date()
    private(set) var hasImportedProfile = false
    private(set) var isLoadingProfile = false
    private(set) var receivingProfileID: UUID?
    private(set) var profileErrorKey: String?
    @ObservationIgnored private let library = CharacterProfileLibrary()
    @ObservationIgnored private var didLoadProfile = false
    @ObservationIgnored private var profile: CharacterProfileInstallation?
    @ObservationIgnored private var stateAsset: CharacterProfileInstallation.Asset?
    @ObservationIgnored private var lastState: State?
    @ObservationIgnored private var latestSnapshotAt = Date.distantPast
    @ObservationIgnored private var latestRoundAt = Date.distantPast
    @ObservationIgnored private var workIntro: Date?
    @ObservationIgnored private var workIntroPresented = false
    @ObservationIgnored private var workIntroTask: Task<Void, Never>?
    @ObservationIgnored private var behaviorTask: Task<Void, Never>?
    @ObservationIgnored private var latestUsage: CodexUsage?
    @ObservationIgnored private var idleUsageCondition: CodexUsage.Condition?
    @ObservationIgnored private var isVisible = false
    @ObservationIgnored private var hasLiveState = false

    func consume(_ snapshot: AgentSnapshot) {
        let state = State(
            deviceID: snapshot.deviceID, sessionID: snapshot.sessionID,
            startedAt: snapshot.startedAt, status: snapshot.agentStatus, isPreparing: snapshot.isPreparing,
            hasActiveTasks: !snapshot.blackboardTasks.isEmpty)
        let previous = lastState
        let connectionChanged = !hasLiveState || previous?.deviceID != state.deviceID
        if previous?.deviceID != state.deviceID {
            latestSnapshotAt = .distantPast
            latestRoundAt = .distantPast
            idleUsageCondition = nil
        }
        let newWork = hasLiveState && previous?.deviceID == state.deviceID
            && state.status.isInProgress && state.sessionID != nil
            && state.startedAt.map { $0 > latestRoundAt && $0 >= latestSnapshotAt } == true
        if state.status.isInProgress, let startedAt = state.startedAt {
            latestRoundAt = max(latestRoundAt, startedAt)
        }
        if let updatedAt = snapshot.updatedAt { latestSnapshotAt = max(latestSnapshotAt, updatedAt) }
        let sessionChanged = state.status != .idle && previous?.sessionID != state.sessionID
        let newerTerminal = (state.status == .completed || state.status == .error)
            && state.startedAt.map { start in previous?.startedAt.map { start > $0 } == true } == true
        let changed = previous?.deviceID != state.deviceID || previous?.trigger != state.trigger
            || previous?.isIdle != state.isIdle || sessionChanged || newWork || newerTerminal
        lastState = state
        let previousDeadline = latestUsage?.nextConditionChange(after: .now)
        latestUsage = snapshot.codexUsage
        hasLiveState = true
        if !state.canShowExhaustedUsage { idleUsageCondition = nil }
        if !changed, !connectionChanged {
            if syncIdleUsage() || ((holdsIdleForUsage || profile?.allowsRandomIdle == false)
                && previousDeadline != latestUsage?.nextConditionChange(after: .now)) {
                updateIdleSchedule()
            }
            return
        }
        if workIntro != nil {
            if state.canPlayWorkIntro, previous?.sessionID == state.sessionID,
               previous?.deviceID == state.deviceID, !newWork { return }
            cancelWorkIntro()
        }
        if newWork, isVisible, state.canPlayWorkIntro, let intro = profile?.choose(.workStarted) {
            play(state.action(announce: false), asset: intro, allowGreeting: false, restart: true)
            workIntro = enteredAt
            scheduleWorkIntroEnd(after: .seconds(5))
            updateIdleSchedule()
            return
        }
        if changed {
            stateAsset = state.trigger.flatMap { profile?.choose($0) }
        }
        if !syncIdleUsage(), !holdsIdleForUsage {
            let configured = state.trigger.map { profile?.hasRules(for: $0) == true } ?? false
            if state.status != .idle || configured || (!action.isIdle && cue != .completed) {
                playState(state, announce: changed, restart: changed && (state.cue != nil || stateAsset != nil))
            }
        }
        updateIdleSchedule()
    }

    func restoreProfile() {
        guard !didLoadProfile, !isLoadingProfile, receivingProfileID == nil else { return }
        didLoadProfile = true
        loadProfile { [library] in try await library.restore() }
    }

    func importProfile(from url: URL) {
        guard !isLoadingProfile, receivingProfileID == nil else { return }
        didLoadProfile = true
        loadProfile { [library] in try await library.install(from: url) }
    }

    func couldNotReadImportedProfile() {
        if !isLoadingProfile, receivingProfileID == nil { profileErrorKey = "profile.errorRead" }
    }

    func reserveProfileSync(_ id: UUID) -> Bool {
        guard !isLoadingProfile, receivingProfileID == nil else { return false }
        receivingProfileID = id
        profileErrorKey = nil
        return true
    }

    func releaseProfileSync(_ id: UUID) {
        if receivingProfileID == id { receivingProfileID = nil }
    }

    func profileBaseline(for id: UUID) async throws -> CharacterProfileLibrary.LANBaseline {
        guard receivingProfileID == id else { throw CancellationError() }
        return try await library.prepareLANBaseline()
    }

    func synchronizeProfile(
        id: UUID, baseline: CharacterProfileLibrary.LANBaseline, through channel: ProfileLANChannel,
        progress: @escaping @MainActor @Sendable (Int, Int) -> Void,
        applying: @escaping @MainActor @Sendable () -> Void
    ) async throws {
        guard receivingProfileID == id else { throw CancellationError() }
        try await channel.sendJSON(baseline.wire)
        let patch = try await channel.readJSON(ProfileLANWire.Patch.self)
        if let plan = try await library.planLANInstallation(patch, from: baseline) {
            let installation = try await library.applyLANInstallation(plan, through: channel, progress: progress, applying: applying)
            didLoadProfile = true
            activateProfile(installation)
        } else if !didLoadProfile, let installation = try await library.restore() {
            didLoadProfile = true
            activateProfile(installation)
        }
    }

    func profileSyncFailed(_ failure: ProfileSyncWire.Reply.Failure) {
        switch failure {
        case .localNetwork: profileErrorKey = "profile.errorLocalNetwork"
        case .busy: break
        case .invalidPacket, .invalidProfile: profileErrorKey = "profile.errorInvalid"
        case .integrity: profileErrorKey = CharacterProfileError.integrity.messageKey
        case .tooLarge: profileErrorKey = "profile.errorSize"
        case .storage: profileErrorKey = "profile.errorSave"
        }
    }

    private func loadProfile(_ operation: @escaping () async throws -> CharacterProfileInstallation?) {
        isLoadingProfile = true
        profileErrorKey = nil
        Task { [weak self] in
            do {
                let installation = try await operation()
                if let installation { self?.activateProfile(installation) }
            } catch {
                self?.profileErrorKey = (error as? CharacterProfileError)?.messageKey ?? "profile.errorRead"
            }
            self?.isLoadingProfile = false
        }
    }

    private func activateProfile(_ installation: CharacterProfileInstallation) {
        cancelWorkIntro()
        profile = installation
        hasImportedProfile = true
        stateAsset = lastState?.trigger.flatMap { installation.choose($0) }
        if hasLiveState, let state = lastState {
            idleUsageCondition = nil
            if !syncIdleUsage() { playState(state, restart: true) }
        }
        updateIdleSchedule()
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if !visible, workIntro != nil { finishWorkIntro() }
        if visible { _ = syncIdleUsage() }
        updateIdleSchedule()
    }

    func suspend() {
        if workIntro != nil {
            cancelWorkIntro()
            stateAsset = lastState?.trigger.flatMap { profile?.choose($0) }
        }
        hasLiveState = false
        idleUsageCondition = nil
        updateIdleSchedule()
        play(.offline)
    }

    func motionPresented(_ entry: Date) {
        guard workIntro == entry, !workIntroPresented else { return }
        workIntroPresented = true
        scheduleWorkIntroEnd(after: .milliseconds(550))
    }

    private func scheduleWorkIntroEnd(after delay: Duration) {
        workIntroTask?.cancel()
        workIntroTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finishWorkIntro()
        }
    }

    private func finishWorkIntro() {
        cancelWorkIntro()
        guard hasLiveState, let state = lastState else { return }
        stateAsset = state.trigger.flatMap { profile?.choose($0) }
        playState(state, restart: true)
    }

    private func cancelWorkIntro() {
        workIntro = nil
        workIntroPresented = false
        workIntroTask?.cancel()
        workIntroTask = nil
    }

    func forget() {
        suspend()
        lastState = nil
        stateAsset = nil
        latestUsage = nil
        latestSnapshotAt = .distantPast
        latestRoundAt = .distantPast
    }

    private func playState(_ state: State, announce: Bool = false, restart: Bool = false) {
        let configured = state.trigger.map { profile?.hasRules(for: $0) == true } ?? false
        let fallback = configured && stateAsset == nil ? .holdPosition : state.action(announce: announce || stateAsset != nil)
        play(fallback, asset: stateAsset, cue: announce ? state.cue : nil, allowGreeting: announce, restart: restart)
    }

    private var holdsIdleForUsage: Bool {
        idleUsageCondition == .exhausted || idleUsageCondition == .recovering
    }

    @discardableResult
    private func syncIdleUsage(at date: Date = .now) -> Bool {
        guard isVisible, hasLiveState, let state = lastState, state.canShowExhaustedUsage else { return false }
        let next = usageCondition(for: state, at: date)
        guard idleUsageCondition != next else { return false }
        let shouldSettle = holdsIdleForUsage || cue == .usageLow
        idleUsageCondition = next
        switch next {
        case .low:
            playUsage(.idleUsageLow, cue: .usageLow)
        case .exhausted:
            playUsage(.usageExhausted, cue: nil)
        case .recovering:
            playUsage(.idleUsageRecovering, cue: .usageRecovering)
        case nil:
            guard shouldSettle else { return false }
            stateAsset = state.trigger.flatMap { profile?.choose($0) }
            playState(state)
        }
        return true
    }

    private func usageCondition(for state: State, at date: Date) -> CodexUsage.Condition? {
        let condition = latestUsage?.condition(at: date)
        return condition == .low && !state.isIdle ? nil : condition
    }

    private func playUsage(_ trigger: CharacterTrigger, cue: CharacterCue?) {
        let asset = profile?.choose(trigger)
        play(asset == nil ? .holdPosition : .daydream, asset: asset, cue: cue, allowGreeting: false, restart: true)
    }

    private func play(
        _ fallback: CharacterAction, asset: CharacterProfileInstallation.Asset? = nil,
        cue: CharacterCue? = nil, allowGreeting: Bool = true, restart: Bool = false
    ) {
        let action: CharacterAction
        let animation: ImportedCharacterAnimation?
        switch asset {
        case .builtin(let builtIn):
            action = builtIn
            animation = nil
        case .imported(let imported, let sceneAction):
            action = sceneAction ?? imported.manifest.baseBuiltinAssetID.flatMap(CharacterAction.profileBuiltin) ?? fallback
            animation = imported
        case nil:
            action = fallback
            animation = nil
        }
        let cue = cue ?? (action == .greeting && allowGreeting ? .greeting : nil)
        guard restart || self.action != action || importedAnimation != animation || self.cue != cue else { return }
        self.action = action
        self.importedAnimation = animation
        self.cue = cue
        enteredAt = .now
    }

    private func updateIdleSchedule() {
        behaviorTask?.cancel()
        behaviorTask = nil
        guard hasLiveState, isVisible, let state = lastState, state.isIdle || holdsIdleForUsage else { return }
        behaviorTask = Task { [weak self] in
            while !Task.isCancelled, let delay = self?.idleDelay(at: .now) {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.advanceIdle()
            }
        }
    }

    private func idleDelay(at date: Date) -> TimeInterval? {
        guard let state = lastState else { return nil }
        if usageCondition(for: state, at: date) != idleUsageCondition { return 0 }
        let boundary = latestUsage?.nextConditionChange(after: date)?.timeIntervalSince(date)
        if holdsIdleForUsage { return boundary }
        guard state.isIdle else { return nil }
        if profile?.allowsRandomIdle == false {
            return cue == .completed || cue == .usageLow ? min(6, boundary ?? 6) : boundary
        }
        let interval = TimeInterval(Int.random(in: action.idleDuration))
        return min(interval, boundary ?? interval)
    }

    private func advanceIdle() {
        guard !syncIdleUsage(), !holdsIdleForUsage, let state = lastState, state.isIdle else { return }
        if profile?.allowsRandomIdle == false {
            if cue == .completed || cue == .usageLow { playState(state) }
        } else if action == .sleeping {
            play(.wakingUp)
        } else if profile?.usesIdleRules == true {
            if let asset = profile?.choose(.idleRandom) { play(.daydream, asset: asset, restart: true) }
        } else {
            let previous: CharacterAction = action == .wakingUp ? .sleeping : action
            if let next = CharacterAction.idleActions.filter({ $0 != previous }).randomElement() { play(next) }
        }
    }
}
