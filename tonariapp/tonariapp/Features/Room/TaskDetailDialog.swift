import Foundation
import SwiftUI

struct TaskDetailDialog: View {
    let task: BlackboardTask
    let detail: TaskDetail?
    let parentTitle: String?
    let isLive: Bool
    let isOnBoard: Bool
    let dismiss: () -> Void
    @Environment(\.appStrings) private var strings

    private let ink = WhiteboardSketch.ink
    private let muted = Color(red: 0.37, green: 0.32, blue: 0.27)

    var body: some View {
        WhiteboardDialog(
            title: task.displayTitle(using: strings),
            accessibilityTitle: strings.text("task.details"),
            dismiss: dismiss
        ) {
            if task.failure != nil {
                Image(systemName: "bolt.slash")
                    .accessibilityHidden(true)
            } else {
                WhiteboardSketch(phase: task.phase)
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                fields
                instruction
                tokenUsage
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(strings.text("task.project"), value: task.project ?? unavailable)
            LabeledContent(strings.text("task.currentStatus"), value: isLive ? status : strings.text("task.previousState", status))
            if isLive, task.failure == nil,
               let step = task.displayStep(using: strings, excluding: status), step != status {
                Text(step).foregroundStyle(muted)
            }
            if let parentTitle {
                LabeledContent(strings.text("task.parent"), value: parentTitle)
            }
            if let startedAt = task.startedAt {
                LabeledContent(strings.text("task.startedAt"), value: startedAt.formatted(date: .omitted, time: .shortened))
            }
            if let tools = task.toolCount, tools > 1 {
                LabeledContent(strings.text("task.parallelCalls"), value: strings.number(tools))
            }
        }
        .font(.subheadline)
    }

    private var instruction: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(strings.text("task.userInstruction")).font(.subheadline.weight(.semibold))
            Text(verbatim: detail?.instruction ?? unavailable)
                .font(.subheadline)
                .foregroundStyle(muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tokenUsage: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let tokens = detail?.tokens {
                let scope = tokens.isSessionTotal ? "task.tokensSession" : "task.tokensTurn"
                LabeledContent(strings.text(scope), value: number(tokens.counts.total))
                    .font(.subheadline.weight(.semibold))
                LabeledContent(strings.text("task.tokensInput"), value: number(tokens.counts.input))
                LabeledContent(strings.text("task.tokensOutput"), value: number(tokens.counts.output))
                Text(strings.text("task.tokensObserved", tokens.observedAt.formatted(date: .omitted, time: .standard)))
                    .font(.caption)
                    .foregroundStyle(muted)
            } else {
                LabeledContent(strings.text("task.tokensTitle"), value: strings.text("task.tokensUnavailable"))
                    .font(.subheadline.weight(.semibold))
            }
        }
        .font(.footnote.monospacedDigit())
        .padding(10)
        .background(ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
    }

    private var status: String {
        if let failure = task.failure { return strings.text(failure.titleKey) }
        let key: String
        if let detail {
            key = detail.isActive && detail.status == .working ? detail.task.phase.titleKey : detail.status.titleKey
        } else {
            key = isOnBoard ? task.phase.titleKey : "task.noLongerActive"
        }
        return strings.text(key)
    }

    private var unavailable: String { strings.text("task.detailUnavailable") }
    private func number(_ value: UInt64) -> String { value.formatted(.number.locale(strings.locale)) }
}
