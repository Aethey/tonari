import Foundation

nonisolated struct DailyAccess: Decodable, Equatable {
    let titles: Bool
    let projects: Bool
    let tokens: Bool
}

nonisolated struct DailyReportQuery: Encodable {
    let requestId = UUID().uuidString
    let start: TimeInterval
    let end: TimeInterval
    let includeTasks: Bool
    let after: String?
}

nonisolated struct DailyReportMessage: Decodable {
    struct Summary: Decodable, Equatable {
        let completed: Int
        let totalTokens: UInt64?
        let incomplete: Bool
    }

    struct Entry: Decodable, Identifiable, Equatable {
        let id: String
        let status: AgentStatus
        let title: String?
        let project: String?
        let startedAt: Date?
        let endedAt: Date?
        let tokens: UInt64?
        let isSubagent: Bool

        var sortDate: Date { startedAt ?? endedAt ?? .distantPast }
    }

    let requestId: String
    let summary: Summary?
    let tasks: [Entry]?
    let next: String?
}

nonisolated struct DailyReportState: Equatable {
    var summary: DailyReportMessage.Summary?
    private(set) var tasks: [DailyReportMessage.Entry] = []
    private(set) var next: String?
    private(set) var tasksLoaded = false
    private var loadedMore = false

    mutating func apply(_ message: DailyReportMessage, after: String?) {
        summary = message.summary
        guard let rows = message.tasks else {
            if summary == nil { clearTasks() }
            return
        }
        tasksLoaded = true
        let replace = after == nil && !loadedMore
        var indexed = Dictionary(uniqueKeysWithValues: (replace ? [] : tasks).map { ($0.id, $0) })
        let newTopRows = after == nil && loadedMore && rows.contains { indexed[$0.id] == nil }
        for row in rows { indexed[row.id] = row }
        tasks = indexed.values.sorted {
            $0.sortDate == $1.sortDate ? $0.id < $1.id : $0.sortDate > $1.sortDate
        }
        if replace || after != nil || newTopRows { next = message.next }
        if after != nil { loadedMore = true }
    }

    mutating func clearTasks() {
        tasks = []
        next = nil
        tasksLoaded = false
        loadedMore = false
    }
}
