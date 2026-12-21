import SwiftUI

struct ThemedBoard<Notice: View>: View {
    let style: RoomStyle
    let size: CGSize
    let tasks: [BlackboardTask]
    let failure: BlackboardTask?
    let live: Bool
    let presented: Bool
    let currentID: String?
    let status: AgentStatus?
    let errorKey: String?
    let connection: String
    let completed: Int?
    let open: (String) -> Void
    let today: () -> Void
    @ViewBuilder let notice: () -> Notice
    @Environment(\.appStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var selected: String?
    @State private var celebration = 0
    @State private var showingSeal = false
    @State private var phases: [String: [BlackboardTask.Phase]] = [:]

    private var compact: Bool { size.height < 166 }
    private var animate: Bool { presented && live && !reduced }
    private var design: Font.Design {
        switch style {
        case .terminal: .monospaced
        case .guild: .serif
        default: .rounded
        }
    }

    private struct Reading: Equatable {
        let id: String
        let start: Date?
        let phase: BlackboardTask.Phase
    }

    private var readings: [Reading] {
        guard live, style == .focus || style == .magnets else { return [] }
        return tasks.map { Reading(id: $0.id, start: $0.startedAt, phase: $0.phase) }
    }

    var body: some View {
        let rows = (failure.map { [$0] } ?? []) + tasks
        VStack(spacing: compact ? 2 : 5) {
            HStack(spacing: 6) {
                Image(systemName: style.icon)
                Text(strings.text(style.titleKey)).fontWeight(.bold)
                if !live && !rows.isEmpty { Text(strings.text("task.lastSynced")) }
                else if !tasks.isEmpty { Text(strings.number(tasks.count)).monospacedDigit() }
                Spacer(minLength: 0)
                Button(action: today) {
                    Label(completed.map { strings.text("daily.cornerCount", strings.number($0)) } ?? strings.text("daily.title"),
                          systemImage: style == .notes ? "tray.full.fill" : "calendar")
                        .padding(.horizontal, 6).frame(minHeight: compact ? 23 : 28)
                        .background(style.ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .accessibilityHint(Text(strings.text("daily.openHint")))
            }
            .font(.system(size: compact ? 11 : 13, weight: .medium, design: design))
            .lineLimit(1).minimumScaleFactor(0.72)
            notice()
            GeometryReader { area in
                if rows.isEmpty {
                    empty
                } else if style == .focus || style == .magnets {
                    focus(rows, area.size)
                } else {
                    list(rows, area.size)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, compact ? 6 : 9)
        .frame(width: size.width, height: size.height)
        .foregroundStyle(style.ink)
        .buttonStyle(.plain)
        .background(style.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style.trim, lineWidth: 4).allowsHitTesting(false))
        .overlay { completionBadge }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.22), radius: 4, y: 3)
        .onChange(of: rows.map(\.id)) { _, ids in
            if let selected, !ids.contains(selected) { self.selected = nil }
        }
        .onChange(of: readings, initial: true) { old, new in
            var next: [String: [BlackboardTask.Phase]] = [:]
            for item in new {
                var history = old.contains(where: { $0.id == item.id && $0.start == item.start })
                    ? phases[item.id] ?? [] : []
                if history.last != item.phase { history.append(item.phase) }
                next[item.id] = Array(history.suffix(3))
            }
            phases = next
        }
        .onChange(of: completed) { before, after in
            guard live, presented, let before, let after, after > before else { return }
            celebration += 1
        }
        .task(id: celebration) {
            guard celebration > 0 else { return }
            showingSeal = true
            do { try await Task.sleep(for: .seconds(1.35)) } catch { return }
            showingSeal = false
        }
    }

    private var completionBadge: some View {
        ZStack {
            if showingSeal && live && presented {
                Label(strings.text("style.finished"), systemImage: style == .guild ? "seal.fill" : "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .bold, design: design))
                    .foregroundStyle(.white).padding(10)
                    .background(Color(red: 0.12, green: 0.39, blue: 0.26), in: RoundedRectangle(cornerRadius: 6))
                    .rotationEffect(.degrees(style == .guild ? -12 : 0))
                    .transition(style == .notes
                        ? .asymmetric(insertion: .scale, removal: .offset(x: size.width * 0.34, y: -size.height * 0.4)
                            .combined(with: .scale(scale: 0.1)).combined(with: .opacity))
                        : .scale(scale: 1.4).combined(with: .opacity))
            }
        }
        .animation(animate ? .easeOut(duration: 0.32) : nil, value: showingSeal)
        .allowsHitTesting(false)
    }

    private var empty: some View {
        VStack(spacing: 5) {
            Image(systemName: live && status == .completed ? "checkmark.seal.fill" : style.icon)
                .font(.title2)
            Text(live ? strings.text(errorKey ?? (status == .completed ? "agent.completed" : status == .error ? "agent.error" : "task.none"))
                      : connection)
                .font(.system(size: 15, weight: .medium, design: design)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func label(_ task: BlackboardTask) -> String {
        let value = strings.text(task.failure?.titleKey ?? task.phase.titleKey)
        return live ? value : strings.text("task.previousState", value)
    }

    private func step(_ task: BlackboardTask) -> String? {
        guard live, task.failure == nil else { return nil }
        return task.displayStep(using: strings, excluding: label(task))
    }

    private func color(_ task: BlackboardTask) -> Color {
        if !live { return Color(white: 0.80) }
        if task.failure != nil { return Color(red: 1, green: 0.56, blue: 0.54) }
        switch task.phase {
        case .waiting: return Color(red: 1, green: 0.69, blue: 0.37)
        case .thinking, .received: return Color(red: 1, green: 0.89, blue: 0.48)
        case .reviewing: return Color(red: 0.80, green: 0.71, blue: 1)
        default: return Color(red: 0.55, green: 0.84, blue: 1)
        }
    }

    private func symbol(_ task: BlackboardTask) -> String {
        if !live { return "wifi.slash" }
        if task.failure != nil { return "exclamationmark.triangle.fill" }
        switch task.phase {
        case .waiting: return "hand.raised.fill"
        case .thinking: return "lightbulb.fill"
        case .received: return "envelope.fill"
        case .reviewing: return "checkmark.shield.fill"
        case .working: return "gearshape.fill"
        case .callingTool: return "hammer.fill"
        }
    }

    private func title(_ task: BlackboardTask) -> String {
        let title = task.displayTitle(using: strings)
        return task.project.map { $0 + " · " + title } ?? title
    }

    private func elapsed(_ task: BlackboardTask) -> some View {
        Group {
            if presented, live, task.failure == nil, let start = task.startedAt, start <= Date.now {
                Text(start, style: .timer)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit().multilineTextAlignment(.trailing)
                    .frame(width: 60).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
    }

    private func list(_ rows: [BlackboardTask], _ area: CGSize) -> some View {
        let notes = style == .notes
        let columns = notes && rows.count > 1 ? 2 : 1
        let lines = min(notes ? 2 : 4, (rows.count + columns - 1) / columns)
        let height = max(notes ? 57 : 43, floor((area.height - CGFloat(lines - 1) * 5) / CGFloat(lines)))
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 5) {
                ForEach(rows) { task in
                    Button { open(task.id) } label: {
                        Group {
                            if notes { sticky(task, height) }
                            else if style == .guild { quest(task, height) }
                            else { flight(task, height) }
                        }
                        .frame(maxWidth: .infinity).frame(height: height)
                        .contentShape(Rectangle())
                    }
                    .accessibilityHint(Text(strings.text("task.detailsAccessibility")))
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func flight(_ task: BlackboardTask, _ height: CGFloat) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol(task)).foregroundStyle(color(task)).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title(task)).bold().lineLimit(height > 80 ? 2 : 1)
                if let detail = step(task) {
                    Text(detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.81)).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(label(task)).font(.system(size: 11, weight: .bold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.68).foregroundStyle(color(task))
                    .id(label(task)).transition(.push(from: .bottom))
                elapsed(task)
            }
            .frame(maxWidth: 93, alignment: .trailing)
            .animation(animate ? .easeInOut(duration: 0.23) : nil, value: label(task))
        }
        .font(.system(size: height > 68 ? 16 : 13, design: .monospaced))
        .padding(.horizontal, 7).frame(height: height)
        .background(.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 4))
        .overlay(alignment: .bottom) { Rectangle().fill(style.accent.opacity(0.45)).frame(height: 1) }
    }

    private func sticky(_ task: BlackboardTask, _ height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label(task), systemImage: symbol(task))
                .font(.system(size: 10, weight: .bold)).lineLimit(1)
            Text(title(task)).font(.system(size: height > 90 ? 17 : 13, weight: .bold, design: .rounded))
                .lineLimit(height > 84 ? 2 : 1)
            if let detail = step(task) { Text(detail).font(.system(size: 11)).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).frame(height: height)
        .background(color(task), in: RoundedRectangle(cornerRadius: 3))
        .overlay(alignment: .topTrailing) {
            Circle().fill(style.trim).frame(width: 7, height: 7).padding(5)
        }
        .shadow(color: .black.opacity(0.16), radius: 1, y: 2)
    }

    private func quest(_ task: BlackboardTask, _ height: CGFloat) -> some View {
        HStack(spacing: 6) {
            if task.parentID != nil || task.isSubagent == true {
                Image(systemName: "arrow.turn.down.right").padding(.leading, 9)
            }
            Image(systemName: task.isSubagent == true ? "person.fill" : "scroll.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text(title(task)).bold().lineLimit(height > 85 ? 2 : 1)
                if let detail = step(task) { Text(detail).font(.system(size: 11)).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Label(label(task), systemImage: symbol(task))
                .font(.system(size: 11, weight: .bold, design: .serif))
                .lineLimit(1).minimumScaleFactor(0.72).frame(maxWidth: 97, alignment: .trailing)
        }
        .font(.system(size: height > 70 ? 17 : 14, design: .serif))
        .foregroundStyle(task.failure != nil || task.phase == .waiting ? style.trim : style.ink)
        .padding(.horizontal, 5).frame(height: height)
        .overlay(alignment: .bottom) { Rectangle().fill(style.trim.opacity(0.35)).frame(height: 1) }
    }

    private func focus(_ rows: [BlackboardTask], _ area: CGSize) -> some View {
        let chosen = rows.first { $0.id == selected } ?? rows.first { $0.phase == .waiting }
            ?? failure ?? rows.first { $0.id == currentID } ?? rows[0]
        let rail = (style == .magnets || area.height < 100) && rows.count > 1 && area.width > 254
        let main = rail ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 4))
        let strip = rail ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 5))
        return main {
            Button { open(chosen.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Label(label(chosen), systemImage: symbol(chosen)).lineLimit(1)
                        Spacer(minLength: 0)
                        elapsed(chosen)
                    }
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(style.dark ? color(chosen) : style.trim)
                    Text(title(chosen)).font(.system(size: area.height < 110 ? 15 : 19, weight: .bold, design: design))
                        .lineLimit(area.height > 138 ? 2 : 1)
                    if let detail = step(chosen) { Text(detail).font(.system(size: 12)).lineLimit(1) }
                    if area.height > 135, live, chosen.failure == nil, let history = phases[chosen.id], history.count > 1 {
                        Text(history.map { strings.text($0.titleKey) }.joined(separator: " → "))
                            .font(.system(size: 11)).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(rail ? Color.white.opacity(0.74) : style.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .accessibilityHint(Text(strings.text("task.detailsAccessibility")))
            if rows.count > 1 {
                ScrollView(rail ? .vertical : .horizontal, showsIndicators: true) {
                    strip {
                        ForEach(rows) { row in
                            Button {
                                if chosen.id == row.id { open(row.id) }
                                else { selected = row.id }
                            } label: {
                                Label(row.displayTitle(using: strings), systemImage: symbol(row))
                                    .font(.system(size: 11, weight: .bold)).lineLimit(1)
                                    .foregroundStyle(Color.black.opacity(0.83))
                                    .frame(width: rail ? 88 : 105, height: rail ? 36 : 31)
                                    .background(color(row), in: RoundedRectangle(cornerRadius: rail ? 4 : 12))
                                    .overlay(RoundedRectangle(cornerRadius: rail ? 4 : 12)
                                        .strokeBorder(chosen.id == row.id ? style.ink : .clear, lineWidth: 2))
                            }
                            .accessibilityLabel(Text(title(row) + " " + label(row)))
                            .accessibilityAddTraits(chosen.id == row.id ? .isSelected : [])
                        }
                    }
                }
                .frame(width: rail ? 89 : nil, height: rail ? nil : 33)
            }
        }
    }
}
