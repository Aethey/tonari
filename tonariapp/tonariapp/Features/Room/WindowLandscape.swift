import SwiftUI

nonisolated struct WindowWeather: Codable, Equatable {
    let south: Bool
    var observed: Int? = nil
    var code: Int = 0
    var clouds: Int = 0
    var day: Bool? = nil
    var sunrise: Int? = nil
    var sunset: Int? = nil
}

/// Drawn on clock or weather changes, with no per-frame particle loop.
struct WindowLandscape {
    enum Season: Int { case spring, summer, autumn, winter }
    let season: Season
    let period: RoomDayPeriod
    let code: Int
    let cover: Double
    let solar: Double?
    var lighting: RoomLighting { period.lighting }
    var night: Bool { lighting.starOpacity > 0 }
    var beam: Double { lighting.windowLightOpacity * (1 - cover * 0.85) }
    var snow: Bool { (71...77).contains(code) || code == 85 || code == 86 }
    var fog: Bool { code == 45 || code == 48 }
    var rain: Bool { code >= 51 && !snow }

    init(date: Date, report: WindowWeather?) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let month = calendar.component(.month, from: date)
        let shift = report?.south == true ? 6 : 0
        season = Season(rawValue: ((month + 9 + shift) % 12) / 3) ?? .winter
        let now = date.timeIntervalSince1970
        let hour = calendar.component(.hour, from: date)
        let fallback = RoomDayPeriod(hour: hour)
        guard let report, let stamp = report.observed, (-900...5400).contains(now - Double(stamp)) else {
            code = 0; cover = 0; period = fallback; solar = nil
            return
        }
        code = report.code
        cover = max(code >= 45 ? 0.86 : code == 3 ? 0.76 : 0, min(1, Double(report.clouds) / 100))
        if let rise = report.sunrise, let set = report.sunset, set > rise, rise > 0,
           now >= Double(rise), now < Double(set) {
            let fraction = (now - Double(rise)) / (Double(set) - Double(rise))
            solar = fraction
            if Double(set) - now <= 3600 { period = .sunset }
            else if fraction < 0.42 { period = .morning }
            else if fraction < 0.58 { period = .noon }
            else { period = .afternoon }
        } else {
            solar = nil
            if (report.sunrise == nil || report.sunset == nil || report.sunrise == report.sunset), report.day == true {
                period = hour < 11 ? .morning : hour < 14 ? .noon : .afternoon
            } else {
                period = hour < 12 ? .beforeDawn : hour < 22 ? .evening : .lateNight
            }
        }
    }

    func draw(_ canvas: RoomDrawing) {
        let p = RoomDrawing.point
        let light = lighting
        let glass = Path(roundedRect: CGRect(x: 6, y: 6, width: 108, height: 84), cornerRadius: 3)
        var d = canvas
        d.context.clip(to: glass)
        d.context.fill(glass, with: .linearGradient(Gradient(colors: [light.sky, light.horizon]),
                                                    startPoint: p(60, 6), endPoint: p(60, 84)))
        if night {
            for star in [p(18, 20), p(33, 15), p(47, 34), p(70, 30), p(96, 43), p(26, 49), p(87, 12)] {
                d.rect(star.x, star.y, 2, 2, RoomDrawing.cream.opacity(light.starOpacity * (1 - cover)))
            }
        }
        if cover < 0.78 {
            switch light.body {
            case .sun(let original):
                let sun = solar.map { p(98 - 76 * $0, 55 - 36 * sin(.pi * $0)) } ?? original
                d.oval(sun.x - 14, sun.y - 14, 28, 28, light.glow.opacity(0.42))
                d.oval(sun.x - 8, sun.y - 8, 16, 16, RoomDrawing.cream)
            case .moon(let center):
                d.oval(center.x - 11, center.y - 11, 22, 22, light.glow.opacity(0.26))
                d.oval(center.x - 6, center.y - 6, 12, 12, RoomDrawing.cream)
                d.oval(center.x - 1, center.y - 5, 9, 9, light.sky.opacity(0.88))
            }
        }
        if cover > 0 {
            d.rect(6, 6, 108, 84, Color(red: 0.29, green: 0.36, blue: 0.48).opacity(cover * 0.60))
            for i in 0..<max(1, Int(cover * 7)) {
                let x = CGFloat(8 + (i * 37) % 90), y = CGFloat(12 + (i * 17) % 31)
                let color = Color.white.opacity(night ? 0.14 : 0.37)
                d.rect(x, y, 31, 5, color, radius: 2)
                d.rect(x + 6, y - 4, 17, 4, color, radius: 1)
            }
        }
        d.polygon([p(5, 74), p(25, 56), p(45, 72), p(71, 43), p(115, 76), p(115, 90), p(5, 90)], light.ridge)
        let frost = Color(red: 0.86, green: 0.94, blue: 1)
        if season == .winter || snow {
            d.polygon([p(59, 56), p(71, 43), p(87, 55), p(74, 52), p(70, 56), p(67, 52)], frost.opacity(0.85))
        }
        d.polygon([p(6, 82), p(55, 69), p(70, 78), p(96, 64), p(114, 77), p(114, 90), p(6, 90)], light.wall)
        // Distant cottages and illuminated windows.
        for x: CGFloat in [40, 70, 81] {
            let y: CGFloat = x == 70 ? 73 : 78
            d.rect(x, y, 10, 9, light.ridge)
            d.polygon([p(x - 2, y), p(x + 5, y - 6), p(x + 12, y)], RoomDrawing.wood)
            d.rect(x + 3, y + 2, 3, 4, night ? RoomDrawing.gold : light.sky)
        }
        let foliage: (Color, Color)
        switch season {
        case .spring: foliage = (Color(red: 0.88, green: 0.50, blue: 0.63), Color(red: 1, green: 0.81, blue: 0.83))
        case .summer: foliage = (Color(red: 0.14, green: 0.47, blue: 0.35), Color(red: 0.58, green: 0.79, blue: 0.37))
        case .autumn: foliage = (Color(red: 0.75, green: 0.26, blue: 0.15), Color(red: 1, green: 0.67, blue: 0.22))
        case .winter: foliage = (Color(red: 0.25, green: 0.43, blue: 0.51), frost)
        }
        for (x, y) in [(CGFloat(18), CGFloat(62)), (31, 71), (94, 67), (108, 49)] {
            d.rect(x - 2, y, 4, 90 - y, RoomDrawing.wood)
            for tier in 0..<3 {
                let w = CGFloat(13 - tier * 2), h = y + 8 - CGFloat(tier * 7)
                d.rect(x - w, h, 2 * w, 9, foliage.0, radius: 3)
                d.rect(x - w + 1, h, w + 4, 4, snow ? frost : foliage.1, radius: 1)
            }
        }
        if night { d.rect(6, 6, 108, 84, light.sky.opacity(0.39)) }
        if fog {
            for y: CGFloat in [37, 48, 66, 76] { d.rect(6, y, 108, 8, frost.opacity(0.36), radius: 3) }
        }
        if snow || rain {
            for i in 0..<(snow ? 36 : 25) {
                let x = CGFloat(7 + i * 29 % 107), y = CGFloat(6 + i * 37 % 81)
                if snow { d.oval(x, y, i.isMultiple(of: 3) ? 3 : 2, 2, frost) }
                else { d.line([p(x, y), p(x - 2, y + 6)], frost.opacity(0.66)) }
            }
            if code >= 95 {
                d.polygon([p(74, 16), p(66, 32), p(72, 31), p(68, 43), p(80, 27), p(74, 28), p(80, 16)], RoomDrawing.cream)
            }
        }
    }
}
