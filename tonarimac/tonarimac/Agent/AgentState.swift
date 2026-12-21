import Foundation

nonisolated enum AgentStatus: String, Codable, Sendable {
    case idle, thinking, coding, searching, testing, reviewing, waiting
    case completed, error, working, unknown

    var localizationKey: String { "agent.\(rawValue)" }
}

nonisolated enum AgentFailureCode: String, Encodable, Sendable {
    case usageLimitExceeded = "usage_limit_exceeded"

    var localizationKey: String { "agent.usageLimitExceeded" }
}

nonisolated enum AgentActivity: Hashable, Sendable {
    case receivedPrompt, working, thinking, callingTool, editing, edited, searching, searched, testing, tested
    case reviewing, waiting, cancelled, completed, error

    var status: AgentStatus {
        switch self {
        case .receivedPrompt, .working, .callingTool: .working
        case .thinking: .thinking
        case .editing, .edited: .coding
        case .searching, .searched: .searching
        case .testing, .tested: .testing
        case .reviewing: .reviewing
        case .waiting: .waiting
        case .cancelled: .idle
        case .completed: .completed
        case .error: .error
        }
    }

    var label: String {
        switch self {
        case .receivedPrompt: "已收到消息，准备处理"
        case .working: "Codex 正在处理任务"
        case .thinking: "Codex 报告正在分析"
        case .callingTool: "正在调用工具"
        case .editing: "正在编辑文件"
        case .edited: "已执行文件编辑"
        case .searching: "正在检索"
        case .searched: "已执行检索"
        case .testing: "正在执行测试命令"
        case .tested: "已执行测试命令"
        case .reviewing: "正在审查"
        case .waiting: "等待本机用户操作"
        case .cancelled: "任务已取消"
        case .completed: "本轮任务已完成"
        case .error: "Codex 报告任务异常"
        }
    }
}

// Only fixed activity codes cross the paired connection.
nonisolated enum AgentStep: String, Encodable, Sendable {
    case editingDocs, editingFiles, readingFiles, searchingCode, searchingWeb
    case runningTests, runningBuild, reviewingChanges, runningCommand, updatingPlan, callingTool

    var activity: AgentActivity {
        switch self {
        case .editingDocs, .editingFiles: .editing
        case .readingFiles, .searchingCode, .searchingWeb: .searching
        case .runningTests: .testing
        case .reviewingChanges: .reviewing
        case .runningBuild, .runningCommand: .working
        case .updatingPlan, .callingTool: .callingTool
        }
    }

    func refined(with proposed: Self?) -> Self {
        guard let proposed else { return self }
        if self == .editingFiles && proposed == .editingDocs { return proposed }
        if self == .callingTool || self == .runningCommand && proposed != .callingTool { return proposed }
        return self
    }
}

nonisolated struct CodexUsage: Equatable, Encodable, Sendable {
    struct Window: Equatable, Encodable, Sendable {
        let remainingPercent: Int
        let windowMinutes: Int?
        let resetsAt: Date?
    }

    let observedAt: Date
    let primary: Window?
    let secondary: Window?
    var prefersFiveHourWindow: Bool? = nil

    var staleAt: Date { observedAt.addingTimeInterval(15 * 60) }

    var displayDates: [Date] {
        let resets = [primary?.resetsAt, secondary?.resetsAt].compactMap { $0 }
        return Set([observedAt, staleAt] + resets.filter { $0 > observedAt }).sorted()
    }
}

nonisolated struct AgentTokenTotals: Equatable, Encodable, Sendable {
    let input: UInt64
    let output: UInt64
    let total: UInt64

    func since(_ baseline: Self) -> Self? {
        guard input >= baseline.input, output >= baseline.output, total >= baseline.total else { return nil }
        return Self(input: input - baseline.input, output: output - baseline.output, total: total - baseline.total)
    }

    static let zero = Self(input: 0, output: 0, total: 0)
}

nonisolated struct AgentTokenReading: Equatable, Encodable, Sendable {
    let counts: AgentTokenTotals
    let isSessionTotal: Bool
    let observedAt: Date
}

nonisolated struct AgentEvent: Sendable {
    struct ProgressHeading: Sendable {
        let text: String?
    }

    enum Kind: Sendable {
        case rolloutOrigin(fromStart: Bool)
        case projectPath(String)
        case spawned(parentID: String, nickname: String?)
        case turnStarted(Date)
        case promptReceived(String?)
        case modelRequested
        case taskInstruction(title: String?, preview: String?)
        case turnEnded(AgentActivity, failure: AgentFailureCode? = nil)
        case activity(AgentActivity, heading: ProgressHeading? = nil)
        case operationRequested(String, AgentActivity, step: AgentStep? = nil)
        case operationStarted(String, AgentActivity, step: AgentStep? = nil)
        case operationEnded(String?, AgentActivity?, heading: ProgressHeading? = nil)
        case waiting(String)
        case heartbeat
        case tokens(limits: CodexUsage?, totals: AgentTokenTotals?)
    }

    let sessionID: String
    let turnID: String?
    let date: Date
    let kind: Kind
}

nonisolated enum AgentProviderUpdate: Sendable {
    case health(AgentProviderHealth)
    case events([AgentEvent])
    case titles([String: String])
    case removed(String)
    case historyMayBePartial(through: Date)
}

nonisolated enum AgentProviderHealth: String, Equatable, Sendable {
    case needsFolder, reading, watching, empty, delayed, inaccessible

    var localizationKey: String { "monitor.\(rawValue)" }
}

@MainActor
protocol AgentEventProvider: AnyObject {
    func start(at directory: URL, receive: @escaping @MainActor @Sendable (AgentProviderUpdate) -> Void)
    func stop()
}

struct AgentSession {
    private static let activeLifetime: TimeInterval = 120
    private static let endNoticeLifetime: TimeInterval = 15

    let id: String
    private(set) var parentID: String?
    private(set) var nickname: String?
    var projectPath: String?
    var title: String?
    private(set) var taskTitle: String?
    private(set) var instructionPreview: String?
    private(set) var tokenReading: AgentTokenReading?
    private var latestTokenTotals: AgentTokenTotals?
    private var latestTokenDate = Date.distantPast
    private var turnTokenBaseline: AgentTokenTotals?
    private var instructionDate = Date.distantPast
    var updatedAt: Date
    var startedAt: Date?
    private(set) var turnID: String?
    private var projectDate = Date.distantPast
    private var turnObservedAt: Date?
    private var lastTurnID: String?
    private(set) var endedAt: Date?
    private(set) var failureCode: AgentFailureCode?
    private var taskTitleDate = Date.distantPast
    private var terminal: AgentActivity?
    private var activity: AgentActivity = .working
    private var activityDate: Date = .distantPast
    private var progressHeading: String?
    private var progressHeadingDate = Date.distantPast
    private var waitingID: String?
    private struct Operation {
        let activity: AgentActivity
        let step: AgentStep?
        let date: Date
    }

    private var operations: [String: Operation] = [:]
    private var requestedOperations: [String: Operation] = [:]
    private var endedOperations: Set<String> = []

    init(id: String, updatedAt: Date) {
        self.id = id
        self.updatedAt = updatedAt
    }

    var projectName: String? {
        projectPath.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    var terminalStatus: AgentStatus? { terminal?.status }

    var failureNoticeDeadline: Date? {
        guard failureCode != nil else { return nil }
        return endedAt?.addingTimeInterval(Self.activeLifetime)
    }

    var activeToolCount: Int {
        let started = operations.values.filter { $0.activity != .thinking && $0.activity != .reviewing }.count
        let pending = requestedOperations.keys.filter { operations[$0] == nil }.count
        return started + pending
    }

    func currentStepText(at now: Date) -> String? {
        guard isActive(at: now), waitingID == nil else { return nil }
        return progressHeading
    }

    private mutating func applyProgressHeading(_ heading: AgentEvent.ProgressHeading?, at date: Date) {
        guard let heading, date >= progressHeadingDate else { return }
        progressHeading = heading.text
        progressHeadingDate = date
    }

    func currentStep(at now: Date) -> AgentStep? {
        guard isActive(at: now), waitingID == nil else { return nil }
        if let operation = latestOperation(in: operations, matching: { $0.value.step != nil }) {
            return operation.step
        }
        return latestOperation(in: requestedOperations) { [operations] in
            operations[$0.key] == nil && $0.value.step != nil
        }?.step
    }

    private func latestOperation(
        in operations: [String: Operation],
        matching predicate: @escaping ((key: String, value: Operation)) -> Bool = { _ in true }
    ) -> Operation? {
        operations.lazy.filter(predicate).max { first, second in
            if first.value.date == second.value.date { return first.key < second.key }
            return first.value.date < second.value.date
        }?.value
    }

    func isActive(at now: Date) -> Bool {
        turnID != nil && now < updatedAt.addingTimeInterval(Self.activeLifetime)
    }

    func followWindow(at now: Date) -> (started: Date, expires: Date)? {
        guard turnID != nil || terminal != nil else { return nil }
        let lifetime = terminal == nil ? Self.activeLifetime : Self.endNoticeLifetime
        let expires = updatedAt.addingTimeInterval(lifetime)
        guard now < expires else { return nil }
        return (turnObservedAt ?? updatedAt, expires)
    }

    func presentation(at now: Date)
        -> (status: AgentStatus, activity: AgentActivity?, nextChange: Date?)
    {
        if let terminal {
            let endsAt = updatedAt.addingTimeInterval(Self.endNoticeLifetime)
            if terminal == .error { return (.error, terminal, nil) }
            if now < endsAt { return (terminal.status, terminal, endsAt) }
            return (.idle, nil, nil)
        }
        guard isActive(at: now) else { return (.unknown, nil, nil) }
        let staleAt = updatedAt.addingTimeInterval(Self.activeLifetime)
        if waitingID != nil { return (.waiting, .waiting, staleAt) }
        if let operation = latestOperation(in: operations) {
            return (operation.activity.status, operation.activity, staleAt)
        }
        if !requestedOperations.isEmpty { return (.working, .callingTool, staleAt) }
        if activity == .receivedPrompt || activity == .thinking {
            return (activity.status, activity, staleAt)
        }
        let activityEndsAt = activityDate.addingTimeInterval(8)
        if activity != .working, now < activityEndsAt {
            return (activity.status, activity, min(activityEndsAt, staleAt))
        }
        return (.working, .working, staleAt)
    }

    mutating func apply(_ event: AgentEvent) {
        if case let .projectPath(path) = event.kind {
            guard event.date >= projectDate else { return }
            projectPath = path
            projectDate = event.date
            return
        }

        switch event.kind {
        case let .rolloutOrigin(fromStart):
            if fromStart, latestTokenTotals == nil {
                latestTokenTotals = .zero
            }
            return
        case let .tokens(_, totals):
            if let totals { applyTokenTotals(totals, at: event.date, turn: event.turnID) }
            guard let turnID, event.turnID == nil || event.turnID == turnID,
                  event.date >= (startedAt ?? .distantPast) else { return }
        case let .spawned(parent, name):
            parentID = parent
            nickname = name
            return
        case let .turnStarted(start):
            guard beginTurn(for: event, started: start) else { return }
            startedAt = min(startedAt ?? start, start)
        case let .promptReceived(title):
            guard let turnID, event.turnID == turnID else { return }
            applyTaskTitle(title, at: event.date)
            markPromptReceived(at: event.date)
        case .modelRequested:
            guard let turnID, event.turnID == turnID,
                  event.date >= activityDate else { return }
            activity = .thinking
            activityDate = event.date
        case let .turnEnded(result, failure):
            guard let id = event.turnID, event.date >= (startedAt ?? .distantPast) else { return }
            if id == lastTurnID {
                // An explicit failure can refine an earlier finish for the same turn.
                guard turnID == nil, result == .error,
                      terminal != .error || (failureCode == nil && failure != nil) else { return }
                terminal = .error
                failureCode = failure
                endedAt = max(endedAt ?? event.date, event.date)
                break
            }
            guard turnID == id || (turnID == nil && event.date >= updatedAt) else { return }
            if turnID == nil {
                startedAt = nil
                turnObservedAt = nil
                taskTitle = nil
                taskTitleDate = .distantPast
                instructionPreview = nil
                tokenReading = nil
                turnTokenBaseline = nil
            }
            turnID = nil
            lastTurnID = id
            endedAt = event.date
            terminal = result
            failureCode = failure
            progressHeading = nil
            waitingID = nil
            operations.removeAll()
            requestedOperations.removeAll()
            endedOperations.removeAll()
        default:
            guard let turnID, event.turnID == nil || event.turnID == turnID, terminal == nil,
                  event.date >= (startedAt ?? .distantPast) else { return }
            switch event.kind {
            case let .taskInstruction(title, preview):
                applyTaskTitle(title, at: event.date)
                applyInstructionPreview(preview, at: event.date)
                markPromptReceived(at: event.date)
            case let .operationRequested(id, finished, step):
                guard requestedOperations[id] == nil, !endedOperations.contains(id),
                      requestedOperations.count < 128 else { return }
                requestedOperations[id] = Operation(activity: finished, step: step, date: event.date)
                leavePreparation(at: event.date)
            case let .operationStarted(id, operation, step):
                guard operations[id] == nil, !endedOperations.contains(id),
                      operations.count < 128 else { return }
                if waitingID == id { waitingID = nil }
                let suggested = requestedOperations[id]?.step
                operations[id] = Operation(activity: operation, step: step?.refined(with: suggested) ?? suggested,
                                           date: event.date)
                if operation != .thinking && operation != .reviewing { leavePreparation(at: event.date) }
            case let .operationEnded(id, result, heading):
                var finished = result
                if let id {
                    guard !endedOperations.contains(id) else { return }
                    if endedOperations.count >= 512 { endedOperations.removeAll(keepingCapacity: true) }
                    endedOperations.insert(id)
                    operations.removeValue(forKey: id)
                    let requested = requestedOperations.removeValue(forKey: id)
                    finished = finished ?? requested?.activity
                }
                if waitingID == id { waitingID = nil }
                applyProgressHeading(heading, at: event.date)
                if let finished, event.date >= activityDate {
                    activity = finished
                    activityDate = event.date
                }
            case let .activity(next, heading):
                applyProgressHeading(heading, at: event.date)
                guard event.date >= activityDate else { return }
                activity = next
                activityDate = event.date
            case let .waiting(id):
                guard !endedOperations.contains(id), waitingID != id else { return }
                waitingID = id
            case .heartbeat:
                break
            default:
                return
            }
        }
        updatedAt = max(updatedAt, event.date)
    }

    private mutating func beginTurn(for event: AgentEvent, started: Date) -> Bool {
        guard let id = event.turnID, id != lastTurnID else { return false }
        if id == turnID { return true }
        guard event.date >= updatedAt else { return false }
        turnID = id
        startedAt = started
        turnObservedAt = event.date
        terminal = nil
        endedAt = nil
        failureCode = nil
        taskTitle = nil
        taskTitleDate = .distantPast
        instructionPreview = nil
        instructionDate = .distantPast
        tokenReading = nil
        turnTokenBaseline = latestTokenDate <= event.date ? latestTokenTotals : nil
        activity = .working
        activityDate = event.date
        progressHeading = nil
        progressHeadingDate = .distantPast
        waitingID = nil
        operations.removeAll()
        requestedOperations.removeAll()
        endedOperations.removeAll()
        return true
    }

    private mutating func applyTaskTitle(_ title: String?, at date: Date) {
        guard let title, date >= taskTitleDate else { return }
        taskTitle = title
        taskTitleDate = date
    }

    func finishedDailyTask(matching turnID: String? = nil) -> DailyTask? {
        guard let terminal, let endedAt, let id = lastTurnID,
              turnID == nil || turnID == id else { return nil }
        return dailyTask(id: id, status: terminal.status, endedAt: endedAt)
    }

    func dailyActiveTask(at now: Date) -> DailyTask? {
        guard let turnID, startedAt != nil else { return nil }
        return dailyTask(id: turnID, status: presentation(at: now).status, endedAt: nil)
    }

    private func dailyTask(id turn: String, status: AgentStatus, endedAt: Date?) -> DailyTask? {
        guard (1...128).contains(turn.utf8.count),
              turn.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 })
        else { return nil }
        return DailyTask(
            id: "\(id):\(turn)", status: status, title: taskTitle,
            project: projectName.flatMap { CodexRollout.displayText($0, maxBytes: 72) },
            startedAt: startedAt, endedAt: endedAt,
            tokens: tokenReading.flatMap { $0.isSessionTotal ? nil : $0.counts.total },
            isSubagent: parentID != nil
        )
    }

    private mutating func applyInstructionPreview(_ preview: String?, at date: Date) {
        guard date >= instructionDate else { return }
        instructionPreview = preview
        instructionDate = date
    }

    private mutating func applyTokenTotals(_ totals: AgentTokenTotals, at date: Date, turn: String?) {
        guard date >= latestTokenDate, turn == nil || turn == (turnID ?? lastTurnID) else { return }
        if let previous = latestTokenTotals, totals.since(previous) == nil {
            turnTokenBaseline = nil
        }
        latestTokenTotals = totals
        latestTokenDate = date
        guard let startedAt, date >= startedAt, turnID != nil || terminal != nil else { return }
        let delta = turnTokenBaseline.flatMap { totals.since($0) }
        let counts = delta ?? totals
        let isSessionTotal = delta == nil
        guard tokenReading?.counts != counts || tokenReading?.isSessionTotal != isSessionTotal else { return }
        tokenReading = AgentTokenReading(counts: counts, isSessionTotal: isSessionTotal, observedAt: date)
    }

    private mutating func markPromptReceived(at date: Date) {
        guard activity == .working, waitingID == nil, operations.isEmpty,
              requestedOperations.isEmpty, endedOperations.isEmpty else { return }
        activity = .receivedPrompt
        activityDate = max(date, activityDate)
    }

    private mutating func leavePreparation(at date: Date) {
        guard date >= activityDate, activity == .receivedPrompt || activity == .thinking else { return }
        activity = .working
        activityDate = date
    }
}

struct AgentSessions {
    private(set) var all: [String: AgentSession] = [:]
    private(set) var daily = DailyHistory()
    private var titles: [String: String] = [:]

    // Hooks may precede task_started. Keep them out of selection, history and BLE
    // until the rollout confirms both identifiers.
    private var pendingHooks: [AgentEvent] = []

    mutating func apply(_ events: [AgentEvent]) {
        let cutoff = Date().addingTimeInterval(-30)
        pendingHooks.removeAll { $0.date <= cutoff }
        for event in events {
            switch event.kind {
            case .promptReceived, .modelRequested:
                guard let turn = event.turnID else { continue }
                if all[event.sessionID]?.turnID == turn {
                    all[event.sessionID]?.apply(event)
                } else if event.date > cutoff {
                    if pendingHooks.count >= 128 { pendingHooks.removeFirst() }
                    pendingHooks.append(event)
                }
                continue
            default:
                break
            }
            if case let .rolloutOrigin(fromStart) = event.kind {
                daily.recordOrigin(session: event.sessionID, fromStart: fromStart, through: event.date)
            }
            if all[event.sessionID] == nil {
                all[event.sessionID] = AgentSession(id: event.sessionID, updatedAt: .distantPast)
                all[event.sessionID]?.title = titles[event.sessionID]
            }
            all[event.sessionID]?.apply(event)
            if case .turnStarted = event.kind, let turn = event.turnID,
               all[event.sessionID]?.turnID == turn, !pendingHooks.isEmpty {
                let matches: (AgentEvent) -> Bool = { $0.sessionID == event.sessionID && $0.turnID == turn }
                for hook in pendingHooks where matches(hook) {
                    all[event.sessionID]?.apply(hook)
                }
                pendingHooks.removeAll(where: matches)
            }
            if case let .tokens(_, totals?) = event.kind {
                daily.recordTokens(totals, event: event)
                if let task = all[event.sessionID]?.finishedDailyTask(),
                   task.endedAt.map({ event.date >= $0 }) == true {
                    daily.recordCompletion(task)
                }
            } else if case .turnEnded = event.kind, let turnID = event.turnID,
                      let task = all[event.sessionID]?.finishedDailyTask(matching: turnID) {
                daily.recordCompletion(task)
            }
        }
        if all.count > 48 {
            for session in sorted.dropFirst(48) { all.removeValue(forKey: session.id) }
        }
    }

    mutating func markHistoryIncomplete(through date: Date) {
        daily.markIncomplete(through: date)
    }

    mutating func applyTitles(_ titles: [String: String]) {
        self.titles = titles
        for id in Array(all.keys) { all[id]?.title = titles[id] }
    }

    mutating func remove(_ id: String) {
        pendingHooks.removeAll { $0.sessionID == id }
        all.removeValue(forKey: id)
    }

    var sorted: [AgentSession] {
        all.values.sorted(by: comesBefore)
    }

    func primary(preferredID: String?, at now: Date) -> AgentSession? {
        if let preferredID, let selected = all[preferredID], selected.parentID == nil { return selected }
        var latest: AgentSession?
        var followed: (session: AgentSession, started: Date)?
        for session in all.values where session.parentID == nil {
            if latest.map({ comesBefore(session, $0) }) ?? true { latest = session }
            guard let turn = session.followWindow(at: now) else { continue }
            if let current = followed {
                if turn.started < current.started { continue }
                if turn.started == current.started, !comesBefore(session, current.session) { continue }
            }
            followed = (session, turn.started)
        }
        let primary = followed?.session ?? latest
        // A quota failure remains visible in its own card while another session is still running.
        if primary?.failureCode != nil,
           let running = all.values.filter({ $0.parentID == nil && $0.isActive(at: now) })
            .min(by: comesBefore) {
            return running
        }
        return primary
    }

    private func comesBefore(_ lhs: AgentSession, _ rhs: AgentSession) -> Bool {
        if lhs.updatedAt == rhs.updatedAt { return lhs.id < rhs.id }
        return lhs.updatedAt > rhs.updatedAt
    }
}
