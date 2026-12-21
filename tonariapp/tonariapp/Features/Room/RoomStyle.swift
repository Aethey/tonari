import SwiftUI

enum RoomStyle: String, CaseIterable {
    case classic, terminal, notes, guild, focus, magnets
    static let key = "tonari.roomStyle"

    var titleKey: String { "style." + rawValue }
    var icon: String {
        switch self {
        case .classic: "pencil.and.scribble"
        case .terminal: "airplane.departure"
        case .notes: "note.text"
        case .guild: "scroll.fill"
        case .focus: "scope"
        case .magnets: "pin.fill"
        }
    }

    var dark: Bool { self == .terminal || self == .focus }
    var ink: Color { dark ? .white : Color(red: 0.20, green: 0.15, blue: 0.13) }
    var surface: Color {
        switch self {
        case .classic: WhiteboardSketch.enamel
        case .terminal: Color(red: 0.055, green: 0.10, blue: 0.15)
        case .notes: Color(red: 0.82, green: 0.62, blue: 0.41)
        case .guild: Color(red: 0.97, green: 0.87, blue: 0.68)
        case .focus: Color(red: 0.10, green: 0.14, blue: 0.24)
        case .magnets: Color(red: 0.85, green: 0.91, blue: 0.88)
        }
    }

    var trim: Color {
        switch self {
        case .classic: RoomDrawing.wood
        case .terminal: Color(red: 0.17, green: 0.31, blue: 0.44)
        case .notes: Color(red: 0.65, green: 0.33, blue: 0.23)
        case .guild: Color(red: 0.42, green: 0.19, blue: 0.14)
        case .focus: Color(red: 0.27, green: 0.25, blue: 0.50)
        case .magnets: Color(red: 0.13, green: 0.41, blue: 0.39)
        }
    }

    var accent: Color {
        switch self {
        case .classic: RoomDrawing.cream
        case .terminal: Color(red: 1, green: 0.77, blue: 0.27)
        case .notes: Color(red: 1, green: 0.76, blue: 0.59)
        case .guild: RoomDrawing.gold
        case .focus: Color(red: 0.48, green: 0.89, blue: 0.98)
        case .magnets: Color(red: 0.67, green: 0.88, blue: 0.68)
        }
    }
}

struct RoomStylePicker: View {
    @AppStorage(RoomStyle.key) private var style = RoomStyle.classic
    @State private var boardOnly = false
    @Environment(\.appStrings) private var strings

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                ForEach(RoomStyle.allCases, id: \.self) { item in
                    Button {
                        style = item
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: item.icon)
                            Text(strings.text(item.titleKey)).lineLimit(2).minimumScaleFactor(0.82)
                            Spacer(minLength: 0)
                            if style == item { Image(systemName: "checkmark") }
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 9)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(style == item ? Color.white : Color.primary)
                        .background(style == item ? item.trim : Color.secondary.opacity(0.10),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(style == item ? .isSelected : [])
                }
            }
            VStack(spacing: 10) {
                Picker(strings.text("style.preview"), selection: $boardOnly) {
                    Text(strings.text("style.room")).tag(false)
                    Text(strings.text("style.board")).tag(true)
                }
                .pickerStyle(.segmented)
                StyleSample(style: style, boardOnly: boardOnly)
                    .aspectRatio(1.85, contentMode: .fit)
                    .frame(maxWidth: 520)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .frame(maxWidth: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        } header: {
            Text(strings.text("style.settings"))
        } footer: {
            Text(strings.text("style.sample"))
        }
    }
}

// Only the selected room is rendered. These examples never enter the live model.
private struct StyleSample: View {
    let style: RoomStyle
    let boardOnly: Bool
    @Environment(\.appStrings) private var strings
    private let canvas = CGSize(width: 740, height: 400)

    var body: some View {
        let layout = RoomLayout(size: canvas, safeArea: EdgeInsets())
        let tasks = [BlackboardTask.Phase.callingTool, .thinking, .waiting].enumerated().map { i, phase in
            BlackboardTask(id: "sample-\(i)", phaseCode: phase.rawValue,
                           title: strings.text("style.example\(i)"), project: i == 2 ? "Studio" : "Tonari",
                           activity: nil, startedAt: nil, isSubagent: i == 1,
                           parentID: i == 1 ? "sample-0" : nil, step: i == 0 ? "editingFiles" : nil)
        }
        GeometryReader { proxy in
            let frame = boardOnly ? CGRect(origin: .zero, size: proxy.size) : layout.board
            ZStack {
                if !boardOnly {
                    RoomAtmosphere(layout: layout, lampIsOn: true, isPaused: true, weather: nil, style: style)
                    let foot = layout.characterFoot(at: .desk)
                    Image("tonari-work-000").resizable().scaledToFit().frame(height: 88 * layout.scale)
                        .position(x: foot.x, y: foot.y - 44 * layout.scale)
                    RoomDeskEdge(layout: layout)
                }
                TaskWhiteboard(agent: AgentState(), connectionTitle: "", isPresented: false, size: frame.size,
                               openTask: { _ in }, dailySummary: nil, openDailyReport: {}, style: style, sample: tasks)
                    .position(x: frame.midX, y: frame.midY)
            }
            .frame(width: boardOnly ? proxy.size.width : canvas.width, height: boardOnly ? proxy.size.height : canvas.height)
            .scaleEffect(boardOnly ? 1 : min(proxy.size.width / canvas.width, proxy.size.height / canvas.height),
                         anchor: .topLeading)
        }
    }
}
