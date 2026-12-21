import Combine
import Foundation
import SwiftUI
import UIKit

private struct RoomClockReading: Equatable {
    let date: Date
    let time: String

    init(date: Date, calendar: Calendar) {
        self.date = date
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        time = formatter.string(from: date)
    }
}

struct RoomAtmosphere: View {
    let layout: RoomLayout
    let lampIsOn: Bool
    let isPaused: Bool
    let weather: WindowWeather?
    let style: RoomStyle
    @State private var reading: RoomClockReading?
    @State private var clockRevision = 0

    private static let clockNotifications: [Notification.Name] = [
        UIApplication.significantTimeChangeNotification,
        .NSSystemTimeZoneDidChange,
        NSLocale.currentLocaleDidChangeNotification
    ]

    var body: some View {
        let bounds = layout.bounds
        let clock = layout.clock
        let current = reading ?? RoomClockReading(date: .now, calendar: .autoupdatingCurrent)
        let landscape = WindowLandscape(date: current.date, report: weather)
        ZStack {
            RoomBackdrop(layout: layout, lampIsOn: lampIsOn, landscape: landscape, style: style)
                .frame(width: bounds.width, height: bounds.height)
                .position(x: bounds.midX, y: bounds.midY)
            RoomWallClock(reading: current, dayPeriod: landscape.period, style: style, size: clock.size)
                .position(x: clock.midX, y: clock.midY)
        }
        .allowsHitTesting(false)
        .task(id: isPaused ? nil : clockRevision) {
            guard !isPaused else { return }
            await updateClock()
        }
        .onReceive(Publishers.MergeMany(Self.clockNotifications.map {
            NotificationCenter.default.publisher(for: $0)
        }).receive(on: RunLoop.main)) { _ in
            clockRevision &+= 1
        }
    }

    private func updateClock() async {
        while !Task.isCancelled {
            let now = Date.now
            let calendar = Calendar.autoupdatingCurrent
            let current = RoomClockReading(date: now, calendar: calendar)
            if current != reading { reading = current }
            let nextMinute = calendar.dateInterval(of: .minute, for: now)?.end ?? now.addingTimeInterval(60)
            do {
                try await Task.sleep(for: .seconds(max(0.01, nextMinute.timeIntervalSinceNow)))
            } catch {
                return
            }
        }
    }
}

private struct RoomWallClock: View {
    let reading: RoomClockReading
    let dayPeriod: RoomDayPeriod
    let style: RoomStyle
    let size: CGSize
    @Environment(\.appStrings) private var strings

    var body: some View {
        let period = strings.text(dayPeriod.titleKey)
        VStack(spacing: 1) {
            Text(reading.time)
                .font(.system(size: min(24, size.height * 0.43), weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(RoomDrawing.cream)
                .lineLimit(1)
                .minimumScaleFactor(0.60)
            Text(period)
                .font(.system(size: min(12, size.height * 0.23), weight: .medium))
                .foregroundStyle(RoomDrawing.cream.opacity(0.77))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(width: size.width, height: size.height)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(style.trim)
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 3)
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(red: 0.15, green: 0.22, blue: 0.21))
                    .padding(4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(strings.text("room.clockAccessibility", reading.time, period)))
    }
}
