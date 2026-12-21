import SwiftUI

struct RoomScene: View {
    let layout: RoomLayout
    let agent: AgentState
    let character: CharacterController
    let crossing: PhoneCrossing
    let weather: WindowWeather?
    let isPaused: Bool
    let connectionTitle: String
    let openTask: (String) -> Void
    let dailySummary: DailyReportMessage.Summary?
    let openDailyReport: () -> Void
    @AppStorage(RoomStyle.key) private var style = RoomStyle.classic
    @State private var deskIsOccupied = false
    @Environment(\.appStrings) private var strings

    var body: some View {
        let board = layout.board
        ZStack {
            RoomAtmosphere(
                layout: layout, lampIsOn: deskIsOccupied && !crossing.onMac && agent.isLive && character.action != .offline,
                isPaused: isPaused, weather: weather, style: style
            )
            TaskWhiteboard(
                agent: agent, connectionTitle: connectionTitle, isPresented: !isPaused, size: board.size,
                openTask: openTask, dailySummary: dailySummary, openDailyReport: openDailyReport, style: style
            )
                .position(x: board.midX, y: board.midY)
            CharacterSprite(
                layout: layout, crossing: crossing, style: style,
                completed: character.cue == .completed && agent.liveStatus == .completed,
                action: character.action, importedAnimation: character.importedAnimation,
                enteredAt: character.enteredAt, bubble: bubble,
                isPaused: isPaused || !agent.isLive, motionPresented: character.motionPresented,
                deskIsOccupied: $deskIsOccupied)
            if deskIsOccupied && !crossing.onMac {
                RoomDeskEdge(layout: layout)
            }
            if crossing.onMac {
                Button(action: crossing.recall) {
                    Label(strings.text(crossing.pending ? "crossing.wait" : "crossing.recall"),
                          systemImage: "desktopcomputer")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(RoomDrawing.cream)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(RoomDrawing.ink.opacity(0.92), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isPaused || crossing.pending || !agent.isLive)
                .position(x: layout.board.midX, y: layout.floorLine)
            }
        }
    }

    private var bubble: String? {
        guard agent.isLive else { return nil }
        switch character.cue {
        case .waiting: return strings.text(AgentStatus.waiting.titleKey)
        case .completed: return strings.text(AgentStatus.completed.titleKey)
        case .error: return strings.text(agent.snapshot?.failure?.titleKey ?? AgentStatus.error.titleKey)
        case .greeting: return strings.text("room.greeting")
        case .usageLow: return strings.text("usage.lowCue")
        case .usageRecovering: return strings.text("usage.recoveringCue")
        case nil: return nil
        }
    }
}
