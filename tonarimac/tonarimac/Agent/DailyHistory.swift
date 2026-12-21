import Foundation

struct DailyTask: Encodable {
    let id: String
    let status: AgentStatus
    var title: String?
    var project: String?
    var startedAt: Date?
    let endedAt: Date?
    var tokens: UInt64?
    let isSubagent: Bool

    var recordedAt: Date { endedAt ?? startedAt ?? .distantPast }
    var sortDate: Date { startedAt ?? recordedAt }
}

struct DailyHistory {
    private struct Reading {
        let time: Date
        let counts: AgentTokenTotals
    }

    private struct Sample {
        let time: Date
        let tokens: UInt64?
    }

    private var completed: [String: DailyTask] = [:]
    private var lastReading: [String: Reading] = [:]
    private var completeOrigins: Set<String> = []
    private var samples: [Sample] = []
    private(set) var incompleteThrough = Date.distantPast

    mutating func recordOrigin(session: String, fromStart: Bool, through date: Date) {
        if fromStart, lastReading[session] == nil {
            completeOrigins.insert(session)
        } else if !fromStart {
            markIncomplete(through: date)
        }
    }

    mutating func markIncomplete(through date: Date) {
        incompleteThrough = max(incompleteThrough, date)
    }

    mutating func recordTokens(_ counts: AgentTokenTotals, event: AgentEvent) {
        let previous = lastReading[event.sessionID]
        if let previous, event.date < previous.time || (event.date == previous.time && counts == previous.counts) { return }
        let tokens: UInt64?
        if let previous {
            tokens = counts.since(previous.counts)?.total
        } else {
            tokens = completeOrigins.remove(event.sessionID) != nil ? counts.total : nil
        }
        lastReading[event.sessionID] = Reading(time: event.date, counts: counts)
        // Repeated totals are common and contain no additional usage.
        if previous == nil || tokens != 0 { samples.append(Sample(time: event.date, tokens: tokens)) }
        if samples.count > 16_384 {
            let removed = samples.prefix(2_048)
            if let last = removed.map(\.time).max() { markIncomplete(through: last) }
            samples.removeFirst(removed.count)
        }
    }

    mutating func recordCompletion(_ task: DailyTask) {
        var task = task
        if let previous = completed[task.id] {
            guard task.recordedAt >= previous.recordedAt else { return }
            task.title = task.title ?? previous.title
            task.project = task.project ?? previous.project
            task.startedAt = task.startedAt ?? previous.startedAt
            task.tokens = task.tokens ?? previous.tokens
        }
        completed[task.id] = task
        if completed.count > 1_024, let oldest = completed.values.min(by: { $0.recordedAt < $1.recordedAt }) {
            completed.removeValue(forKey: oldest.id)
            markIncomplete(through: oldest.recordedAt)
        }
    }

    func finished(in day: DateInterval) -> [DailyTask] {
        completed.values.filter { $0.recordedAt >= day.start && $0.recordedAt < day.end }
    }

    func usage(in day: DateInterval) -> (total: UInt64?, incomplete: Bool) {
        var total: UInt64?
        var incomplete = false
        for sample in samples where sample.time >= day.start && sample.time < day.end {
            guard let tokens = sample.tokens else {
                incomplete = true
                continue
            }
            let (sum, overflow) = (total ?? 0).addingReportingOverflow(tokens)
            if overflow { return (nil, true) }
            total = sum
        }
        return (total, incomplete)
    }
}
