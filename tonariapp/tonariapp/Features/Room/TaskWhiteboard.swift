import Foundation
import SwiftUI

struct TaskWhiteboard: View {
    private struct Note: Identifiable {
        let id: String
        let title: String
        let isCurrent: Bool
        var phase: BlackboardTask.Phase?
        var parentID: String?
        var step: String?
        var isFailure = false
        var isPlaceholder = false

        // Session IDs keep the handwriting treatment stable across status snapshots.
        var seed: UInt64 {
            id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        }
    }

    private struct PlacedNote: Identifiable {
        let note: Note
        let frame: CGRect
        var id: String { note.id }
    }

    let agent: AgentState
    let connectionTitle: String
    let isPresented: Bool
    let size: CGSize
    let openTask: (String) -> Void
    let dailySummary: DailyReportMessage.Summary?
    let openDailyReport: () -> Void
    let style: RoomStyle
    var sample: [BlackboardTask]? = nil
    @State private var doodle: WhiteboardDoodle.Kind?
    @Environment(\.appStrings) private var strings

    private let ink = WhiteboardSketch.ink
    private let mutedInk = Color(red: 0.33, green: 0.29, blue: 0.25)
    private let enamel = WhiteboardSketch.enamel
    private let failureInk = Color(red: 0.48, green: 0.22, blue: 0.13)

    var body: some View {
        let tasks = sample ?? sortedTasks
        let failed = agent.snapshot?.failedBlackboardTask
        let showsFailure = failed != nil || (tasks.isEmpty && agent.snapshot?.failure != nil)
        if style == .classic {
            classic(tasks: tasks, failed: failed, showsFailure: showsFailure)
        } else {
            ThemedBoard(style: style, size: size, tasks: tasks, failure: failed, live: live, presented: isPresented,
                        currentID: sample?.first?.id ?? agent.snapshot?.blackboardSessionID,
                        status: agent.snapshot?.agentStatus, errorKey: agent.snapshot?.failure?.titleKey, connection: connectionTitle,
                        completed: live ? dailySummary?.completed : nil, open: openTask, today: openDailyReport) {
                usageNotice(showsFailure: showsFailure)
            }
            .id(style)
        }
    }

    private var live: Bool { sample != nil || agent.isLive }

    private func classic(tasks: [BlackboardTask], failed: BlackboardTask?, showsFailure: Bool) -> some View {
        VStack(alignment: .leading, spacing: size.height < 170 ? 2 : 4) {
            heading(for: tasks)

            usageNotice(showsFailure: showsFailure)

            taskNotes(for: tasks, failed: failed)
                .frame(minHeight: 0, maxHeight: .infinity)

            if tasks.isEmpty, !showsFailure, live, let snapshot = agent.snapshot,
               let activity = nonempty(strings.activity(snapshot.activity)),
               activity != strings.text(snapshot.agentStatus.titleKey) {
                Text(activity)
                    .font(handwritten(activity, size: min(13, max(9, size.height * 0.057)), relativeTo: .footnote))
                    .foregroundStyle(mutedInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
            }

            statusLine(for: tasks, hasFailureCard: failed != nil)
        }
        .padding(.horizontal, min(24, size.width * 0.052))
        .padding(.vertical, min(20, size.height * 0.079))
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background { boardFrame }
        .accessibilityElement(children: .contain)
        .onChange(of: tasks.isEmpty && failed == nil, initial: true) { _, empty in
            guard empty else { return }
            doodle = WhiteboardDoodle.Kind.allCases.filter { $0 != doodle }.randomElement()
        }
    }

    @ViewBuilder
    private func usageNotice(showsFailure: Bool) -> some View {
        let now = Date.now
        if isPresented, live, let usage = agent.snapshot?.codexUsage,
           let window = usage.currentWindow(at: now), window.remainingPercent == 0,
           usageNotice(usage, at: now, showsFailure: showsFailure) != nil {
            let cutoff = window.resetsAt?.addingTimeInterval(-CodexUsage.boardLead) ?? usage.staleAt
            let firstTick = cutoff.addingTimeInterval(-ceil(cutoff.timeIntervalSince(now) / 60) * 60 + 0.05)
            TimelineView(.periodic(from: firstTick, by: 60)) { context in
                if let title = usageNotice(usage, at: max(context.date, .now), showsFailure: showsFailure) {
                    Label(title, systemImage: "exclamationmark.circle")
                        .font(handwritten(title, size: min(13, max(10, size.height * 0.057)), relativeTo: .footnote))
                        .foregroundStyle(style.dark ? Color.orange : failureInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.70)
                }
            }
        }
    }

    private func usageNotice(_ usage: CodexUsage, at date: Date, showsFailure: Bool) -> String? {
        guard let window = usage.currentWindow(at: date), window.remainingPercent == 0 else { return nil }
        guard let reset = window.resetsAt else {
            return showsFailure ? nil : strings.text("usage.exhaustedUnknownReset")
        }
        let seconds = reset.timeIntervalSince(date)
        guard seconds >= CodexUsage.boardLead else { return nil }
        let minutes = Int((seconds / 60).rounded(.up))
        let hours = minutes / 60
        let remaining = minutes % 60
        let duration = hours > 0
            ? strings.text("usage.countdownHours", strings.number(hours), strings.number(remaining))
            : strings.text("usage.countdownMinutes", strings.number(remaining))
        return strings.text(showsFailure ? "usage.boardResetCountdown" : "usage.boardExhausted", duration)
    }

    private func heading(for tasks: [BlackboardTask]) -> some View {
        let fontSize = min(14, max(9, size.height * 0.063))
        let project = tasks.count <= 1 ? nonempty(tasks.isEmpty ? agent.snapshot?.projectName : tasks.first?.project) : nil
        let summary = live ? dailySummary : nil
        let tally = summary.map { strings.text("daily.cornerCount", strings.number($0.completed)) }
            ?? strings.text("daily.title")
        return HStack(spacing: 8) {
            if let project {
                Text(project)
                    .font(handwritten(project, size: fontSize, relativeTo: .footnote))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel(Text(strings.text("task.projectAccessibility", project)))
            }
            Spacer(minLength: 0)
            Button(action: openDailyReport) {
                Text(tally)
                    .font(handwritten(tally, size: fontSize, relativeTo: .footnote))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(strings.text("daily.openHint")))
        }
        .foregroundStyle(mutedInk)
    }

    private var sortedTasks: [BlackboardTask] {
        guard let snapshot = agent.snapshot else { return [] }
        let tasks = snapshot.blackboardTasks.sorted { $0.id < $1.id }
        let ids = Set(tasks.map(\.id))
        let children = Dictionary(grouping: tasks) { task in
            task.parentID.flatMap { ids.contains($0) ? $0 : nil } ?? ""
        }
        var ordered: [BlackboardTask] = []
        var visited: Set<String> = []
        func appendBranch(_ task: BlackboardTask) {
            guard visited.insert(task.id).inserted else { return }
            ordered.append(task)
            for child in children[task.id, default: []] { appendBranch(child) }
        }
        for root in children["", default: []] { appendBranch(root) }
        for task in tasks { appendBranch(task) }
        return ordered
    }

    private func displayedNotes(for tasks: [BlackboardTask], failed: BlackboardTask?) -> [Note] {
        var notes = tasks.map { task in
            Note(
                id: task.id, title: task.displayTitle(using: strings),
                isCurrent: task.id == agent.snapshot?.blackboardSessionID,
                phase: task.phase, parentID: task.parentID,
                step: live ? task.displayStep(using: strings, excluding: strings.text(task.phase.titleKey)) : nil
            )
        }
        if let failed, let failure = failed.failure {
            let status = strings.text(failure.titleKey)
            let failureNote = Note(
                id: failed.id, title: failed.displayTitle(using: strings), isCurrent: false,
                step: live ? status : strings.text("task.previousState", status), isFailure: true
            )
            // Keep the failure in the first group even when the board scrolls.
            notes.insert(failureNote, at: min(notes.count, 3))
        }
        if !notes.isEmpty { return notes }
        let title = strings.text(live ? "task.none" : "task.awaitingMac")
        return [Note(id: "empty", title: title, isCurrent: false, isPlaceholder: true)]
    }

    private func taskNotes(for tasks: [BlackboardTask], failed: BlackboardTask?) -> some View {
        let notes = displayedNotes(for: tasks, failed: failed)
        return GeometryReader { area in
            if notes.count <= 4 {
                noteGroup(notes[...], size: area.size)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(stride(from: 0, to: notes.count, by: 4)), id: \.self) { start in
                            noteGroup(notes[start..<min(start + 4, notes.count)], size: area.size)
                        }
                    }
                }
            }
        }
    }

    private func noteGroup(_ notes: ArraySlice<Note>, size: CGSize) -> some View {
        let placed = notes.enumerated().map { index, note in
            PlacedNote(note: note, frame: noteFrame(index: index, count: notes.count, in: size))
        }
        let frames = Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0.frame) })
        return ZStack {
            Canvas { context, _ in
                for child in placed {
                    guard let parentID = child.note.parentID, parentID != child.id,
                          let parent = frames[parentID] else { continue }
                    drawArrow(from: parent, to: child.frame, centerY: size.height * 0.5, in: context)
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)

            ForEach(placed) { item in
                noteButton(item, isOnlyNote: notes.count == 1)
                    .position(x: item.frame.midX, y: item.frame.midY)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func noteButton(_ item: PlacedNote, isOnlyNote: Bool) -> some View {
        if item.note.isPlaceholder {
            inkNote(item.note, in: item.frame, isOnlyNote: isOnlyNote)
        } else {
            Button { openTask(item.id) } label: {
                inkNote(item.note, in: item.frame, isOnlyNote: isOnlyNote)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(item.note.title))
            .accessibilityValue(Text(accessibilityStatus(for: item.note)))
            .accessibilityHint(Text(strings.text("task.detailsAccessibility")))
        }
    }

    private func accessibilityStatus(for note: Note) -> String {
        if note.isFailure { return note.step ?? "" }
        guard let phase = note.phase else { return "" }
        let status = strings.text(phase.titleKey)
        return live ? (note.step ?? status) : strings.text("task.previousState", status)
    }

    private func noteFrame(index: Int, count: Int, in size: CGSize) -> CGRect {
        let slots: [CGRect]
        switch count {
        case 1:
            slots = [CGRect(x: 0.08, y: 0.11, width: 0.84, height: 0.75)]
        case 2:
            slots = [
                CGRect(x: 0.03, y: 0.01, width: 0.86, height: 0.43),
                CGRect(x: 0.24, y: 0.55, width: 0.75, height: 0.42)
            ]
        case 3:
            slots = [
                CGRect(x: 0.06, y: 0.01, width: 0.85, height: 0.43),
                CGRect(x: 0.02, y: 0.58, width: 0.43, height: 0.39),
                CGRect(x: 0.55, y: 0.54, width: 0.44, height: 0.41)
            ]
        default:
            slots = [
                CGRect(x: 0.01, y: 0.01, width: 0.49, height: 0.43),
                CGRect(x: 0.59, y: 0.06, width: 0.40, height: 0.40),
                CGRect(x: 0.05, y: 0.58, width: 0.36, height: 0.39),
                CGRect(x: 0.51, y: 0.54, width: 0.47, height: 0.43)
            ]
        }
        let slot = slots[index]
        return CGRect(
            x: slot.minX * size.width, y: slot.minY * size.height,
            width: slot.width * size.width, height: slot.height * size.height
        )
    }

    private func inkNote(_ note: Note, in cell: CGRect, isOnlyNote: Bool) -> some View {
        let seed = note.seed
        let tiltLimit = min(5.2, 19 * Double(cell.height / max(1, cell.width)))
        let angle = Double(Int(seed % 9) - 4) * tiltLimit / 4
        let hasWideSlot = cell.width > size.width * 0.64
        let indent = hasWideSlot ? 24 : 10
        let xInset = min(cell.width * 0.20, CGFloat(indent)) * CGFloat((seed >> 4) % 7 + 2) / 8
        let yOffset = CGFloat(Int((seed >> 8) % 5) - 2) * min(cell.height * 0.045, 1.7)
        let color = note.isPlaceholder ? mutedInk : ink
        let largest: CGFloat = isOnlyNote ? 30 : 21
        let variation = CGFloat((seed >> 12) % 7) * 0.018
        let fontSize = min(largest, max(10, cell.height * ((isOnlyNote ? 0.39 : 0.29) + variation)))
        let textWidth = max(1, cell.width - xInset - 8)
        let textHeight = max(1, cell.height - min(10, cell.height * 0.22))
        let stepSize = min(12, max(8, fontSize * 0.67))
        let stepHeight = ceil(stepSize * 1.28)
        let markHeight: CGFloat = textHeight < 35 ? 3 : 6
        let titleLines = note.isPlaceholder || textHeight >= fontSize * 2.4 + stepHeight + markHeight + 2 ? 2 : 1
        return VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: note.isPlaceholder ? .center : .top, spacing: 5) {
                if note.isFailure {
                    Image(systemName: "bolt.slash")
                        .font(.system(size: min(20, fontSize), weight: .medium))
                        .foregroundStyle(failureInk)
                        .accessibilityHidden(true)
                } else if let phase = note.phase {
                    WhiteboardSketch(phase: phase)
                        .frame(width: min(34, fontSize * 1.22), height: min(34, fontSize * 1.22))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(note.title)
                        .font(handwritten(note.title, size: fontSize, relativeTo: isOnlyNote ? .headline : .subheadline))
                        .foregroundStyle(color)
                        .lineLimit(titleLines)
                        .minimumScaleFactor(0.70)
                    if !note.isPlaceholder {
                        Text(note.step ?? "")
                            .font(.system(size: stepSize, weight: .medium))
                            .foregroundStyle(note.isFailure ? failureInk : mutedInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(height: stepHeight, alignment: .topLeading)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if note.isPlaceholder, let doodle {
                    let width = min(54, cell.width * 0.24, cell.height * 0.62)
                    WhiteboardDoodle(kind: doodle).frame(width: width, height: width * 0.8)
                }
            }
            if note.isCurrent {
                Canvas { context, size in
                    var drawing = context
                    drawing.scaleBy(x: 1, y: size.height / 6)
                    let mark = RoomDrawing(context: drawing)
                    let p = RoomDrawing.point
                    mark.line([p(1, 2.4), p(size.width * 0.38, 1.4), p(size.width - 1, 1.8)], color, width: 1.75)
                    mark.line([p(5, 5), p(size.width * 0.46, 4.3), p(size.width * 0.82, 4.5)], color.opacity(0.67), width: 1.2)
                }
                .frame(width: min(113, textWidth * 0.71), height: markHeight)
                .accessibilityHidden(true)
            } else if !note.isPlaceholder {
                Color.clear.frame(height: markHeight).accessibilityHidden(true)
            }
        }
        .frame(width: textWidth, height: textHeight, alignment: .leading)
        .rotationEffect(.degrees(note.isPlaceholder ? 0 : angle))
        .offset(x: xInset, y: note.isPlaceholder ? 0 : yOffset)
        .frame(width: cell.width, height: cell.height, alignment: .leading)
        .clipped()
        .opacity(live || note.isPlaceholder ? 1 : 0.68)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(note.title))
        .accessibilityValue(Text(accessibilityStatus(for: note)))
        .accessibilitySortPriority(note.isCurrent ? 1 : 0)
    }

    private func drawArrow(from source: CGRect, to target: CGRect, centerY: CGFloat, in context: GraphicsContext) {
        let p = RoomDrawing.point
        let start: CGPoint
        let tip: CGPoint
        let firstHandle: CGPoint
        let secondHandle: CGPoint
        let direction: CGPoint
        let gap: CGFloat
        if (source.midY < centerY) == (target.midY < centerY) {
            let right = target.midX > source.midX
            start = p(right ? source.maxX + 1 : source.minX - 1, source.midY)
            tip = p(right ? target.minX - 2 : target.maxX + 2, target.midY)
            let bend = (start.x + tip.x) * 0.5
            firstHandle = p(bend, start.y - 2)
            secondHandle = p(bend, tip.y)
            direction = p(right ? 1 : -1, 0)
            gap = abs(tip.x - start.x)
        } else {
            let down = target.midY > source.midY
            start = p(source.midX, down ? source.maxY + 1 : source.minY - 1)
            tip = p(target.midX, down ? target.minY - 2 : target.maxY + 2)
            firstHandle = p(start.x + 3, centerY)
            secondHandle = p(tip.x, centerY)
            direction = p(0, down ? 1 : -1)
            gap = abs(tip.y - start.y)
        }
        guard gap >= 3 else { return }

        var stroke = Path()
        stroke.move(to: start)
        stroke.addCurve(to: tip, control1: firstHandle, control2: secondHandle)
        let color = ink.opacity(live ? 0.78 : 0.50)
        context.stroke(stroke, with: .color(color), style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
        let length = min(6, gap * 0.80)
        let spread = length * 0.54
        let base = p(tip.x - direction.x * length, tip.y - direction.y * length)
        RoomDrawing(context: context).line(
            [p(base.x - direction.y * spread, base.y + direction.x * spread), tip,
             p(base.x + direction.y * spread, base.y - direction.x * spread)],
            color, width: 1.45
        )
    }

    private func statusTitle(for tasks: [BlackboardTask]) -> String {
        guard let snapshot = agent.snapshot else { return connectionTitle }
        if tasks.count > 1 {
            return strings.text(live ? "task.activeCount" : "task.lastSyncedCount", strings.number(tasks.count))
        }
        let title = strings.text(tasks.first?.phase.titleKey ?? snapshot.failure?.titleKey ?? snapshot.agentStatus.titleKey)
        return live ? title : strings.text("task.previousState", title)
    }

    private func statusLine(for tasks: [BlackboardTask], hasFailureCard: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if !tasks.isEmpty || !hasFailureCard {
                Text(statusTitle(for: tasks))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
            if let snapshot = agent.snapshot, tasks.isEmpty || (tasks.count == 1 && tasks.first?.id == snapshot.blackboardSessionID) {
                if let updatedAt = snapshot.updatedAt {
                    Text(updatedAt.formatted(date: .omitted, time: .shortened))
                        .accessibilityLabel(Text(strings.text(
                            "task.updatedAccessibility", updatedAt.formatted(date: .abbreviated, time: .standard)
                        )))
                }
                if tasks.count == 1, isPresented, live, snapshot.agentStatus.isInProgress, snapshot.startedAt != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        duration(snapshot, at: context.date)
                    }
                } else {
                    duration(snapshot, at: .now)
                }
            }
        }
        .font(.system(size: min(12, max(9, size.height * 0.057)), weight: .medium, design: .monospaced))
        .foregroundStyle(mutedInk)
        .lineLimit(1)
        .minimumScaleFactor(0.72)
    }

    @ViewBuilder
    private func duration(_ snapshot: AgentSnapshot, at date: Date) -> some View {
        if let elapsed = snapshot.elapsed(at: date, isLive: live) {
            let value = elapsed.formatted(.time(pattern: .hourMinuteSecond))
            Text(value).accessibilityLabel(Text(strings.text("task.elapsedAccessibility", value)))
        }
    }

    private var boardFrame: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 7)
                .fill(enamel)
                .shadow(color: .black.opacity(0.23), radius: 8, x: 0, y: 5)
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color(red: 0.84, green: 0.81, blue: 0.74), lineWidth: 1.5)
            Canvas { context, size in
                let marks = RoomDrawing(context: context)
                let p = RoomDrawing.point
                marks.line([p(10, 4), p(size.width - 12, 4)], .white.opacity(0.75), width: 1)
                marks.line([p(12, size.height * 0.75), p(size.width * 0.20, size.height * 0.77)],
                           ink.opacity(0.035), width: 5)
                marks.line([p(size.width * 0.78, size.height - 23), p(size.width * 0.93, size.height - 21)],
                           ink.opacity(0.032), width: 4)
            }
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(ink)
                    .frame(width: 7, height: 4.5)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.73, green: 0.70, blue: 0.64))
                    .frame(width: 19, height: 4.5)
            }
            .rotationEffect(.degrees(-3))
            .padding(.trailing, 13)
            .padding(.bottom, 2)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func handwritten(_ text: String, size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        WhiteboardSketch.handwritten(text, size: size, relativeTo: style, language: strings.language)
    }

    private func nonempty(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
