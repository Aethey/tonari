import Foundation
import SwiftUI

struct CodexUsageLantern: View {
    let usage: CodexUsage
    let isLive: Bool
    @State private var showsDetails = false
    @Environment(\.appStrings) private var strings

    var body: some View {
        TimelineView(.explicit(updateDates)) { timeline in
            let now = max(timeline.date, Date.now)
            let percent = usage.currentWindow(at: now)?.remainingPercent
            Button {
                showsDetails = true
            } label: {
                HStack(spacing: 5) {
                    lantern(percent: percent)
                    Text(percent.map(percentLabel) ?? "–")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(RoomDrawing.cream.opacity(isLive && percent != nil ? 1 : 0.65))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.black.opacity(0.24), in: Capsule())
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(strings.text("usage.title")))
            .accessibilityValue(Text(accessibilityReading(percent)))
            .accessibilityHint(Text(strings.text("usage.detailsAccessibility")))
            .popover(isPresented: $showsDetails) {
                details(at: now)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private var updateDates: [Date] {
        let now = Date.now
        let deadlines = [usage.staleAt, usage.primary?.resetsAt, usage.secondary?.resetsAt]
        return [now] + Set(deadlines.compactMap { $0 }.filter { $0 > now }).sorted()
    }

    private func accessibilityReading(_ percent: Int?) -> String {
        guard let percent else { return strings.text("usage.waiting") }
        return strings.text(isLive ? "usage.remainingAccessibility" : "usage.offlineAccessibility", percentLabel(percent))
    }

    private func lantern(percent: Int?) -> some View {
        let color = (percent ?? 0) > 20 ? RoomDrawing.gold : RoomDrawing.rust
        let glow = percent == nil || !isLive ? RoomDrawing.cream.opacity(0.35) : color
        return VStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 1)
                .fill(glow)
                .frame(width: 9, height: 3)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(RoomDrawing.ink)
                RoundedRectangle(cornerRadius: 2)
                    .fill(glow.opacity(0.72))
                    .frame(height: 13 * CGFloat(percent ?? 0) / 100)
                    .padding(2)
                Image(systemName: "sparkle")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(glow)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 17, height: 17)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(glow, lineWidth: 1))
            RoundedRectangle(cornerRadius: 1)
                .fill(glow)
                .frame(width: 11, height: 2)
        }
        .accessibilityHidden(true)
    }

    private func details(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(strings.text("usage.title"), systemImage: "sparkles")
                .font(.headline)
            if let primary = usage.primary { usageRow(primary, fallbackTitle: strings.text("usage.primary"), at: date) }
            if let secondary = usage.secondary { usageRow(secondary, fallbackTitle: strings.text("usage.secondary"), at: date) }
            Divider()
            Text(strings.text(isLive ? "usage.observedAt" : "usage.lastObservedAt", formatted(usage.observedAt)))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(idealWidth: 230)
    }

    private func usageRow(_ window: CodexUsage.Window, fallbackTitle: String, at date: Date) -> some View {
        let didReset = window.hasReset(by: date)
        let oldReading = !isLive || date >= usage.staleAt
        let percent = percentLabel(window.remainingPercent)
        let value = didReset ? strings.text("usage.waiting") : oldReading ? strings.text("usage.previous", percent) : percent
        return VStack(alignment: .leading, spacing: 3) {
            LabeledContent(windowTitle(window.windowMinutes, fallback: fallbackTitle), value: value)
                .font(.subheadline.monospacedDigit())
            if let resetsAt = window.resetsAt, !didReset {
                Text(strings.text("usage.resetsAt", formatted(resetsAt)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func windowTitle(_ minutes: Int?, fallback: String) -> String {
        guard let minutes else { return fallback }
        if minutes.isMultiple(of: 1_440) {
            let days = minutes / 1_440
            return strings.text(days == 1 ? "usage.day" : "usage.days", strings.number(days))
        }
        if minutes.isMultiple(of: 60) {
            let hours = minutes / 60
            return strings.text(hours == 1 ? "usage.hour" : "usage.hours", strings.number(hours))
        }
        return strings.text(minutes == 1 ? "usage.minute" : "usage.minutes", strings.number(minutes))
    }

    private func percentLabel(_ percent: Int) -> String {
        (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(strings.locale))
    }

    private func formatted(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
