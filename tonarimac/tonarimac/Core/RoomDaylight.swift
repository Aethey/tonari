import CoreGraphics
import SwiftUI

enum RoomDayPeriod: String {
    case morning, noon, afternoon, sunset, evening, lateNight, beforeDawn

    var titleKey: String { "room.period.\(rawValue)" }

    init(hour: Int) {
        switch hour {
        case 6..<11: self = .morning
        case 11..<13: self = .noon
        case 13..<17: self = .afternoon
        case 17..<19: self = .sunset
        case 19..<22: self = .evening
        case 22..<24: self = .lateNight
        default: self = .beforeDawn
        }
    }

    var lighting: RoomLighting {
        switch self {
        case .morning:
            RoomLighting(
                wall: 0x776065, floor: 0x8A5E4D, sky: 0x85B8D8, horizon: 0xFFE0BC, ridge: 0x779598,
                glow: 0xFFCB8C, light: 0.23, stars: 0, body: .sun(CGPoint(x: 91, y: 39))
            )
        case .noon:
            RoomLighting(
                wall: 0x827473, floor: 0x93694F, sky: 0x59A5D1, horizon: 0xD0F0E4, ridge: 0x618B86,
                glow: 0xFFF0C2, light: 0.28, stars: 0, body: .sun(CGPoint(x: 73, y: 17))
            )
        case .afternoon:
            RoomLighting(
                wall: 0x79606C, floor: 0x855B48, sky: 0x72B0CB, horizon: 0xF5CEA9, ridge: 0x718C88,
                glow: 0xFFD29D, light: 0.20, stars: 0, body: .sun(CGPoint(x: 32, y: 30))
            )
        case .sunset:
            RoomLighting(
                wall: 0x624355, floor: 0x744843, sky: 0x72618D, horizon: 0xF7A273, ridge: 0x6A607D,
                glow: 0xF3A36F, light: 0.22, stars: 0, body: .sun(CGPoint(x: 42, y: 63))
            )
        case .evening:
            RoomLighting(
                wall: 0x40354D, floor: 0x64434A, sky: 0x343C69, horizon: 0x756686, ridge: 0x4B5974,
                glow: 0xC6BEDD, light: 0.11, stars: 0.48, body: .moon(CGPoint(x: 94, y: 24))
            )
        case .lateNight:
            RoomLighting(
                wall: 0x28253B, floor: 0x483344, sky: 0x182343, horizon: 0x354764, ridge: 0x354558,
                glow: 0xAAB8E8, light: 0.07, stars: 0.82, body: .moon(CGPoint(x: 77, y: 19))
            )
        case .beforeDawn:
            RoomLighting(
                wall: 0x343446, floor: 0x51414D, sky: 0x283450, horizon: 0x746B85, ridge: 0x465665,
                glow: 0xA7B4D9, light: 0.09, stars: 0.34, body: .moon(CGPoint(x: 28, y: 40))
            )
        }
    }
}

struct RoomLighting {
    enum CelestialBody {
        case sun(CGPoint)
        case moon(CGPoint)
    }

    let wall: Color
    let floor: Color
    let sky: Color
    let horizon: Color
    let ridge: Color
    let glow: Color
    let windowLightOpacity: Double
    let starOpacity: Double
    let body: CelestialBody

    init(wall: UInt32, floor: UInt32, sky: UInt32, horizon: UInt32, ridge: UInt32,
         glow: UInt32, light: Double, stars: Double, body: CelestialBody) {
        self.wall = Self.color(wall)
        self.floor = Self.color(floor)
        self.sky = Self.color(sky)
        self.horizon = Self.color(horizon)
        self.ridge = Self.color(ridge)
        self.glow = Self.color(glow)
        self.windowLightOpacity = light
        self.starOpacity = stars
        self.body = body
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 0xFF) / 255,
              green: Double((rgb >> 8) & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255)
    }
}
