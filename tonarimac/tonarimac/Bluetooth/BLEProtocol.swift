import Foundation

struct BlackboardTask: Encodable, Equatable {
    enum Phase: Int, Encodable {
        case working = 0, thinking, callingTool, waiting, reviewing, received
    }

    let id: String
    let phase: Phase
    var title: String? = nil
    var project: String? = nil
    var activity: String? = nil
    var startedAt: Date? = nil
    var toolCount: Int? = nil
    var isSubagent: Bool? = nil
    var parentID: String? = nil
    var step: AgentStep? = nil
    var stepText: String? = nil
    var failureCode: AgentFailureCode? = nil

    enum CodingKeys: String, CodingKey {
        case id, phase = "s", title = "t", project = "p", activity = "a"
        case startedAt = "b", toolCount = "n", isSubagent = "c", parentID = "r", step = "d", stepText = "x", failureCode = "f"
    }
}

struct StateSnapshot: Encodable, Equatable {
    let protocolVersion = BLEFrame.version
    let type = "state_snapshot"
    let deviceId: String
    let sessionId: String?
    let sequence: UInt64
    var projectName: String?
    var taskName: String?
    let status: AgentStatus
    var activity: String?
    var startedAt: Date?
    let updatedAt: Date
    var codexUsage: CodexUsage?
    var activeTasks: [BlackboardTask]?
    var dailyAccess: DailyAccess? = nil
    var failureCode: AgentFailureCode? = nil
    var recentFailure: BlackboardTask? = nil

    func hasSameContent(as other: Self) -> Bool {
        sessionId == other.sessionId && projectName == other.projectName && taskName == other.taskName
            && status == other.status && activity == other.activity && startedAt == other.startedAt
            && codexUsage?.primary == other.codexUsage?.primary && codexUsage?.secondary == other.codexUsage?.secondary
            && codexUsage?.prefersFiveHourWindow == other.codexUsage?.prefersFiveHourWindow
            && activeTasks == other.activeTasks && dailyAccess == other.dailyAccess
            && failureCode == other.failureCode && recentFailure == other.recentFailure
    }

    func compactForRead() -> Self {
        var result = self
        result.projectName = nil
        result.taskName = nil
        result.activity = nil
        result.startedAt = nil
        result.codexUsage = nil
        result.activeTasks = nil
        result.recentFailure = nil
        return result
    }

    func notificationData(using encoder: JSONEncoder) -> Data? {
        // Leave space for the tag, Base64URL expansion and the maximum sealed-envelope header.
        let budget = 2_990
        guard let full = try? encoder.encode(self) else { return nil }
        if full.count <= budget { return full }
        guard let activeTasks, !activeTasks.isEmpty else { return nil }

        var reduced = self
        reduced.activeTasks = activeTasks.map { task in
            var compact = task
            if compact.step != nil || compact.stepText != nil { compact.activity = nil }
            compact.startedAt = nil
            compact.toolCount = nil
            return compact
        }
        if let data = try? encoder.encode(reduced), data.count <= budget { return data }

        var summaries = activeTasks.map { BlackboardTask(id: $0.id, phase: $0.phase, isSubagent: $0.isSubagent) }
        reduced.activeTasks = summaries
        if let data = try? encoder.encode(reduced), data.count > budget {
            reduced = compactForRead()
            reduced.activeTasks = summaries
            if let failure = recentFailure {
                reduced.recentFailure = BlackboardTask(
                    id: failure.id, phase: failure.phase, isSubagent: failure.isSubagent,
                    failureCode: failure.failureCode
                )
            }
            if let data = try? encoder.encode(reduced), data.count > budget {
                // In the tightest snapshots the failure, task IDs and phases take precedence.
                summaries = activeTasks.map { BlackboardTask(id: $0.id, phase: $0.phase) }
                reduced.activeTasks = summaries
            }
        }
        guard var baseline = try? encoder.encode(reduced), baseline.count <= budget else { return nil }
        if activeTasks.contains(where: { $0.parentID != nil }) {
            let linked = zip(summaries, activeTasks).map { summary, original in
                var task = summary
                task.parentID = original.parentID
                return task
            }
            reduced.activeTasks = linked
            if let data = try? encoder.encode(reduced), data.count <= budget {
                summaries = linked
                baseline = data
            }
        }
        var withSteps = summaries
        var remaining = budget - baseline.count
        let primaryID = sessionId?.replacingOccurrences(of: "-", with: "")
        let primaryIndex = activeTasks.firstIndex { $0.id == primaryID }
        let stepOrder = (primaryIndex.map { [$0] } ?? []) + activeTasks.indices.filter { $0 != primaryIndex }
        for index in stepOrder {
            guard let step = activeTasks[index].step else { continue }
            let bytes = step.rawValue.utf8.count + 7 // JSON member added to a nonempty object.
            guard remaining >= bytes else { continue }
            withSteps[index].step = step
            remaining -= bytes
        }
        if withSteps != summaries {
            reduced.activeTasks = withSteps
            if let data = try? encoder.encode(reduced), data.count <= budget {
                summaries = withSteps
                baseline = data
            }
        }

        // Split remaining title space evenly and reserve room for JSON escaping.
        let titleBudget = ((budget - baseline.count) / summaries.count - 7) / 2
        if titleBudget >= 6 {
            let titled = zip(summaries, activeTasks).map { summary, original in
                var task = summary
                task.title = original.title.flatMap { CodexRollout.displayText($0, maxBytes: titleBudget) }
                return task
            }
            reduced.activeTasks = titled
            if let data = try? encoder.encode(reduced), data.count <= budget {
                summaries = titled
                baseline = data
            }
        }

        remaining = budget - baseline.count
        for index in stepOrder {
            guard let text = activeTasks[index].stepText, let encoded = try? encoder.encode(text) else { continue }
            let bytes = encoded.count + 5 // Comma, quoted key and colon.
            guard remaining >= bytes else { continue }
            summaries[index].stepText = text
            remaining -= bytes
        }
        reduced.activeTasks = summaries
        guard let data = try? encoder.encode(reduced), data.count <= budget else { return baseline }
        return data
    }
}

struct BLECommand: Decodable {
    let protocolVersion: Int
    let type: String
    var clientId: String?
    var clientNonce: String?
    var proof: String?
    var detailTaskId: String?
    var detailRequestId: String?
    var daily: DailyQuery?
    var updateWeather: Bool?
    var roomWeather: WindowWeather?
    var crossingVersion: Int?
    var crossingRevision: UInt64?
    var crossing: CrossingCommand?
    var profileSyncVersion: Int?
    var profileSyncReply: ProfileSyncWire.Reply?
}

struct DailyAccess: Encodable, Equatable {
    let titles: Bool
    let projects: Bool
    let tokens: Bool
}

struct DailyQuery: Decodable {
    let requestId: String
    let start: TimeInterval
    let end: TimeInterval
    let includeTasks: Bool
    let after: String?

    func interval(at now: Date) -> DateInterval? {
        let now = now.timeIntervalSince1970
        guard UUID(uuidString: requestId) != nil,
              (72_000...100_800).contains(end - start), start <= now + 300, end > now - 300,
              (after?.utf8.count ?? 0) <= 165 else { return nil }
        return DateInterval(start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end))
    }
}

struct DailyReportMessage: Encodable {
    struct Summary: Encodable {
        let completed: Int
        let totalTokens: UInt64?
        let incomplete: Bool
    }

    let protocolVersion = BLEFrame.version
    let type = "daily_report"
    let requestId: String
    var summary: Summary? = nil
    var tasks: [DailyTask]? = nil
    var next: String? = nil
}

struct TaskDetail: Encodable, Equatable {
    let task: BlackboardTask
    let status: AgentStatus
    let isActive: Bool
    let instruction: String?
    let tokens: AgentTokenReading?
}

struct TaskDetailMessage: Encodable, Equatable {
    let protocolVersion = BLEFrame.version
    let type = "task_detail"
    let taskId: String
    let requestId: String
    let detail: TaskDetail?
}

struct BLEReply: Encodable {
    let protocolVersion = BLEFrame.version
    let type: String
    var deviceId: String? = nil
    var deviceName: String? = nil
    var serverNonce: String? = nil
    var proof: String? = nil
    var paired: Bool? = nil
    var code: String? = nil
    var latestSequence: UInt64? = nil
}

enum BLEFrame {
    static let version = 1
    static let headerSize = 8
    static let maxMessageSize = 4_096
    static let maxChunkCount = 512
    static let attributeLimit = 512

    struct Chunk {
        let id: UInt32
        let index: Int
        let count: Int
        let data: Data

        init?(_ packet: Data) {
            guard packet.count > BLEFrame.headerSize, packet.count <= BLEFrame.attributeLimit else { return nil }
            let header = Array(packet.prefix(BLEFrame.headerSize))
            id = UInt32(header[0]) << 24 | UInt32(header[1]) << 16 | UInt32(header[2]) << 8 | UInt32(header[3])
            index = Int(header[4]) << 8 | Int(header[5])
            count = Int(header[6]) << 8 | Int(header[7])
            guard count > 0, count <= BLEFrame.maxChunkCount, index < count else { return nil }
            data = Data(packet.dropFirst(BLEFrame.headerSize))
        }
    }

    static func split(_ message: Data, id: UInt32, maxLength: Int) -> [Data]? {
        let payloadSize = min(maxLength, attributeLimit) - headerSize
        guard payloadSize > 0, !message.isEmpty, message.count <= maxMessageSize else { return nil }
        let count = (message.count + payloadSize - 1) / payloadSize
        guard count <= maxChunkCount else { return nil }

        return (0..<count).map { index in
            var frame = Data([
                UInt8(truncatingIfNeeded: id >> 24), UInt8(truncatingIfNeeded: id >> 16),
                UInt8(truncatingIfNeeded: id >> 8), UInt8(truncatingIfNeeded: id),
                UInt8(index >> 8), UInt8(truncatingIfNeeded: index),
                UInt8(count >> 8), UInt8(truncatingIfNeeded: count)
            ])
            let start = index * payloadSize
            let end = min(start + payloadSize, message.count)
            frame.append(message.subdata(in: start..<end))
            return frame
        }
    }
}

struct BLEReassembler {
    enum Result {
        case partial, complete(Data), invalid
    }

    private struct Partial {
        let count: Int
        let expires: Date
        var chunks: [Int: Data] = [:]
        var bytes = 0
    }

    private var partials: [UInt32: Partial] = [:]
    private var completed: [UInt32: Date] = [:]

    mutating func receive(_ chunk: BLEFrame.Chunk, now: Date) -> Result {
        partials = partials.filter { $0.value.expires > now }
        completed = completed.filter { $0.value > now }
        guard completed[chunk.id] == nil else { return .partial }
        guard partials[chunk.id] != nil || partials.count < 4 else { return .invalid }
        var message = partials[chunk.id] ?? Partial(count: chunk.count, expires: now.addingTimeInterval(15))
        guard message.count == chunk.count else { return .invalid }
        if let existing = message.chunks[chunk.index] {
            return existing == chunk.data ? .partial : .invalid
        }

        message.bytes += chunk.data.count
        guard message.bytes <= BLEFrame.maxMessageSize else { return .invalid }
        message.chunks[chunk.index] = chunk.data
        guard message.chunks.count == message.count else {
            partials[chunk.id] = message
            return .partial
        }
        partials.removeValue(forKey: chunk.id)
        if completed.count >= 32, let oldest = completed.min(by: { $0.value < $1.value })?.key {
            completed.removeValue(forKey: oldest)
        }
        completed[chunk.id] = now.addingTimeInterval(15)
        var data = Data()
        for index in 0..<message.count {
            guard let part = message.chunks[index] else { return .invalid }
            data.append(part)
        }
        return .complete(data)
    }
}
