import Foundation

nonisolated enum AgentStatus: String, Hashable, Decodable {
    case idle, thinking, coding, searching, testing, reviewing, waiting, completed, error, working, unknown

    var titleKey: String { "agent.\(rawValue)" }

    var isInProgress: Bool {
        switch self {
        case .thinking, .coding, .searching, .testing, .reviewing, .waiting, .working: true
        case .idle, .completed, .error, .unknown: false
        }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .unknown
    }
}

nonisolated struct CodexUsage: Decodable {
    enum Condition {
        case low, exhausted, recovering
    }

    static let recoveryLead: TimeInterval = 10 * 60
    static let boardLead: TimeInterval = 30 * 60

    struct Window: Decodable {
        let remainingPercent: Int
        let windowMinutes: Int?
        let resetsAt: Date?

        func hasReset(by date: Date) -> Bool {
            resetsAt.map { $0 <= date } ?? false
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let percent = try fields.decode(Int.self, forKey: .remainingPercent)
            guard (0...100).contains(percent) else {
                throw DecodingError.dataCorruptedError(forKey: .remainingPercent, in: fields, debugDescription: "Expected 0…100 percent")
            }
            remainingPercent = percent
            windowMinutes = (try? fields.decode(Int.self, forKey: .windowMinutes)).flatMap { $0 > 0 ? $0 : nil }
            resetsAt = try? fields.decode(Date.self, forKey: .resetsAt)
        }

        private enum CodingKeys: CodingKey {
            case remainingPercent, windowMinutes, resetsAt
        }
    }

    let observedAt: Date
    let primary: Window?
    let secondary: Window?
    let prefersFiveHourWindow: Bool?

    var staleAt: Date { observedAt.addingTimeInterval(15 * 60) }

    var monitoredWindow: Window? {
        if prefersFiveHourWindow == true,
           let fiveHour = [primary, secondary].compactMap({ $0 }).first(where: { $0.windowMinutes == 300 }) {
            return fiveHour
        }
        return primary ?? secondary
    }

    func currentWindow(at date: Date) -> Window? {
        guard let window = monitoredWindow, !window.hasReset(by: date) else { return nil }
        // A confirmed exhausted window still has a scheduled reset even without another report.
        if window.remainingPercent == 0, window.resetsAt != nil { return window }
        return date < staleAt ? window : nil
    }

    func condition(at date: Date) -> Condition? {
        guard let window = currentWindow(at: date) else { return nil }
        if window.remainingPercent == 0 {
            return window.resetsAt.map { $0.timeIntervalSince(date) <= Self.recoveryLead } == true
                ? .recovering : .exhausted
        }
        return window.remainingPercent <= 10 ? .low : nil
    }

    func nextConditionChange(after date: Date) -> Date? {
        guard let window = currentWindow(at: date), window.remainingPercent <= 10 else { return nil }
        if window.remainingPercent == 0, let reset = window.resetsAt {
            let recovery = reset.addingTimeInterval(-Self.recoveryLead)
            return recovery > date ? recovery : reset
        }
        return min(window.resetsAt ?? staleAt, staleAt)
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        observedAt = try fields.decode(Date.self, forKey: .observedAt)
        primary = try? fields.decode(Window.self, forKey: .primary)
        secondary = try? fields.decode(Window.self, forKey: .secondary)
        prefersFiveHourWindow = try? fields.decode(Bool.self, forKey: .prefersFiveHourWindow)
        guard primary != nil || secondary != nil else {
            throw DecodingError.dataCorruptedError(forKey: .primary, in: fields, debugDescription: "Expected a usage window")
        }
    }

    private enum CodingKeys: CodingKey {
        case observedAt, primary, secondary, prefersFiveHourWindow
    }
}

nonisolated enum AgentFailure: String {
    case usageLimitExceeded = "usage_limit_exceeded"

    var titleKey: String { "task.failure.usageLimitExceeded" }
}

nonisolated struct BlackboardTask: Decodable, Identifiable {
    enum Step: String {
        case editingDocs, editingFiles, readingFiles, searchingCode, searchingWeb
        case runningTests, runningBuild, reviewingChanges, runningCommand, updatingPlan, callingTool

        var titleKey: String { "task.step.\(rawValue)" }
    }

    enum Phase: Int {
        case working = 0, thinking, callingTool, waiting, reviewing, received

        var titleKey: String {
            switch self {
            case .working: "task.phase.working"
            case .thinking: "agent.thinking"
            case .callingTool: "task.phase.tool"
            case .waiting: "task.phase.waiting"
            case .reviewing: "task.phase.review"
            case .received: "task.phase.received"
            }
        }

    }

    let id: String
    let phaseCode: Int
    let title: String?
    let project: String?
    let activity: String?
    let startedAt: Date?
    var toolCount: Int? = nil
    var isSubagent: Bool? = nil
    var parentID: String? = nil
    var step: String? = nil
    var stepText: String? = nil
    var failureCode: String? = nil

    var phase: Phase { Phase(rawValue: phaseCode) ?? .working }
    var failure: AgentFailure? { failureCode.flatMap(AgentFailure.init(rawValue:)) }
    func displayTitle(using strings: AppStrings) -> String {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty, title != project?.trimmingCharacters(in: .whitespacesAndNewlines) {
            return title
        }
        return strings.text(isSubagent == true ? "task.unnamedSubtask" : "task.unnamed")
    }

    func displayStep(using strings: AppStrings, excluding status: String) -> String? {
        if let original = stepText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !original.isEmpty, !original.contains(where: \.isNewline),
           original.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            return original
        }
        if let step, let known = Step(rawValue: step) { return strings.text(known.titleKey) }
        guard let fallback = strings.activity(activity)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !fallback.isEmpty, fallback != status else { return nil }
        return fallback
    }

    enum CodingKeys: String, CodingKey {
        case id, phaseCode = "s", title = "t", project = "p", activity = "a"
        case startedAt = "b", toolCount = "n", isSubagent = "c", parentID = "r", step = "d"
        case stepText = "x", failureCode = "f"
    }
}

nonisolated struct TaskDetail: Decodable {
    struct TokenReading: Decodable {
        struct Counts: Decodable {
            let input: UInt64
            let output: UInt64
            let total: UInt64
        }

        let counts: Counts
        let isSessionTotal: Bool
        let observedAt: Date
    }

    let task: BlackboardTask
    let status: AgentStatus
    let isActive: Bool
    let instruction: String?
    let tokens: TokenReading?
}

nonisolated struct TaskDetailMessage: Decodable {
    let taskId: String
    let requestId: String
    let detail: TaskDetail?
}

nonisolated struct AgentSnapshot: Decodable {
    let deviceID: String
    let sessionID: String?
    let sequence: UInt64
    let projectName: String?
    let taskName: String?
    let status: AgentStatus?
    let activity: String?
    let startedAt: Date?
    let updatedAt: Date?
    let codexUsage: CodexUsage?
    let activeTasks: [BlackboardTask]?
    let dailyAccess: DailyAccess?
    let failureCode: String?
    let recentFailure: BlackboardTask?

    var agentStatus: AgentStatus { status ?? .unknown }
    var failure: AgentFailure? {
        guard agentStatus == .error else { return nil }
        return failureCode.flatMap(AgentFailure.init(rawValue:))
    }
    var blackboardSessionID: String? { sessionID?.replacingOccurrences(of: "-", with: "") }
    var isPreparing: Bool {
        agentStatus == .working && (
            activity == "已收到消息，准备处理"
            || activeTasks?.contains { $0.id == blackboardSessionID && $0.phase == .received } == true
        )
    }

    var blackboardTasks: [BlackboardTask] {
        if let activeTasks { return activeTasks }
        guard let id = blackboardSessionID, agentStatus.isInProgress || agentStatus == .waiting else { return [] }
        let phase: BlackboardTask.Phase
        switch agentStatus {
        case .thinking: phase = .thinking
        case .waiting: phase = .waiting
        case .reviewing: phase = .reviewing
        case .coding, .searching, .testing: phase = .callingTool
        case .working where isPreparing: phase = .received
        default: phase = .working
        }
        return [BlackboardTask(
            id: id, phaseCode: phase.rawValue, title: taskName, project: projectName,
            activity: activity, startedAt: startedAt
        )]
    }

    var failedBlackboardTask: BlackboardTask? {
        if let recentFailure, !recentFailure.id.isEmpty, recentFailure.failure != nil,
           !blackboardTasks.contains(where: { $0.id == recentFailure.id }) {
            return recentFailure
        }
        guard let failure, let id = blackboardSessionID, !id.isEmpty,
              !blackboardTasks.contains(where: { $0.id == id }) else { return nil }
        return BlackboardTask(
            id: id, phaseCode: BlackboardTask.Phase.working.rawValue, title: taskName,
            project: projectName, activity: nil, startedAt: startedAt, failureCode: failure.rawValue
        )
    }

    func blackboardTask(id: String) -> BlackboardTask? {
        if let task = blackboardTasks.first(where: { $0.id == id }) { return task }
        guard let failedBlackboardTask, failedBlackboardTask.id == id else { return nil }
        return failedBlackboardTask
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "deviceId"
        case sessionID = "sessionId"
        case sequence, projectName, taskName, status, activity, startedAt, updatedAt, codexUsage, activeTasks, dailyAccess
        case failureCode, recentFailure
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try fields.decode(String.self, forKey: .deviceID)
        sessionID = try fields.decodeIfPresent(String.self, forKey: .sessionID)
        sequence = try fields.decode(UInt64.self, forKey: .sequence)
        projectName = try fields.decodeIfPresent(String.self, forKey: .projectName)
        taskName = try fields.decodeIfPresent(String.self, forKey: .taskName)
        status = try fields.decodeIfPresent(AgentStatus.self, forKey: .status)
        activity = try fields.decodeIfPresent(String.self, forKey: .activity)
        startedAt = try fields.decodeIfPresent(Date.self, forKey: .startedAt)
        updatedAt = try fields.decodeIfPresent(Date.self, forKey: .updatedAt)
        codexUsage = try? fields.decode(CodexUsage.self, forKey: .codexUsage)
        dailyAccess = try? fields.decode(DailyAccess.self, forKey: .dailyAccess)
        failureCode = try? fields.decode(String.self, forKey: .failureCode)
        recentFailure = try? fields.decode(BlackboardTask.self, forKey: .recentFailure)
        let tasks = try? fields.decode([BlackboardTask].self, forKey: .activeTasks)
        var ids: Set<String> = []
        activeTasks = tasks?.filter { !$0.id.isEmpty && ids.insert($0.id).inserted }
    }

    static func decode(_ data: Data) throws -> Self {
        try decodeMessage(Self.self, from: data)
    }

    static func decodeMessage<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { source in
            let value = try source.singleValueContainer()
            let string = try value.decode(String.self)
            let isUTC = ["Z", "+00:00", "+0000"].contains(where: string.hasSuffix)
            guard isUTC,
                let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string))
                    ?? (try? Date.ISO8601FormatStyle().parse(string))
            else {
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Expected a UTC ISO 8601 timestamp")
            }
            return date
        }
        return try decoder.decode(type, from: data)
    }

    func elapsed(at date: Date, isLive: Bool) -> Duration? {
        guard let startedAt else { return nil }
        let end: Date
        if isLive && agentStatus.isInProgress {
            end = date
        } else if let updatedAt {
            end = updatedAt
        } else {
            return nil
        }
        return .seconds(max(0, end.timeIntervalSince(startedAt)))
    }
}
