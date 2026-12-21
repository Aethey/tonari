import Foundation
import SwiftUI

struct DailyReportDialog: View {
    let report: DailyReportState
    let isLive: Bool
    let access: DailyAccess?
    let loadMore: () -> Void
    let dismiss: () -> Void
    @Environment(\.appStrings) private var strings

    private let ink = WhiteboardSketch.ink

    var body: some View {
        let title = strings.text("daily.title")
        WhiteboardDialog(title: title, accessibilityTitle: title, dismiss: dismiss) {
            WhiteboardSketch(phase: .reviewing)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                if let summary = report.summary {
                    totals(summary)
                }
                if report.tasksLoaded {
                    if report.tasks.isEmpty {
                        Text(strings.text("daily.empty")).font(.subheadline)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(report.tasks) { task in taskRow(task) }
                        }
                        if report.next != nil && isLive {
                            Button(strings.text("daily.more"), action: loadMore)
                                .buttonStyle(.bordered)
                                .frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    Text(strings.text(access != nil || !isLive ? "daily.waiting" : "daily.unavailable"))
                        .font(.subheadline)
                }
            }
        }
    }

    private func totals(_ summary: DailyReportMessage.Summary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(strings.text("daily.completed"), value: strings.number(summary.completed))
            LabeledContent(
                strings.text("daily.totalTokens"),
                value: summary.totalTokens.map(number)
                    ?? strings.text(access?.tokens == false ? "daily.tokensHidden" : "task.tokensUnavailable")
            )
            if !isLive { Text(strings.text("daily.cached")).font(.caption) }
            if summary.incomplete { Text(strings.text("daily.partial")).font(.caption) }
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .padding(10)
        .background(ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
    }

    private func taskRow(_ task: DailyReportMessage.Entry) -> some View {
        let title = task.title ?? strings.text(task.isSubagent ? "task.unnamedSubtask" : "task.unnamed")
        let status = task.endedAt != nil && task.status == .idle ? "activity.cancelled" : task.status.titleKey
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: title)
                    .font(WhiteboardSketch.handwritten(title, size: 16, relativeTo: .subheadline, language: strings.language))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(strings.text(status)).font(.caption)
            }
            if let project = task.project {
                Text(verbatim: project).font(.footnote)
            }
            HStack(alignment: .firstTextBaseline) {
                if let start = task.startedAt, let end = task.endedAt {
                    Text(strings.text("daily.timeRange", time(start), time(end)))
                } else if let date = task.startedAt ?? task.endedAt {
                    Text(time(date))
                }
                Spacer(minLength: 6)
                if let tokens = task.tokens { Text(strings.text("daily.entryTokens", number(tokens))) }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(ink.opacity(0.75))
            Divider()
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
    private func number(_ count: UInt64) -> String { count.formatted(.number.locale(strings.locale)) }
}
