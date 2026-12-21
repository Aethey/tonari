import CoreGraphics
import SwiftUI

struct RoomBackdrop: View {
    let layout: RoomLayout
    let lampIsOn: Bool
    let landscape: WindowLandscape
    let style: RoomStyle

    private let shadow = Color.black.opacity(0.25)
    private let plum = Color(red: 0.17, green: 0.14, blue: 0.24)
    private var wine: Color { style == .classic ? Color(red: 0.39, green: 0.27, blue: 0.42) : style.trim }
    private var lilac: Color { style == .classic ? Color(red: 0.55, green: 0.42, blue: 0.60) : style.accent }
    private let oak = Color(red: 0.37, green: 0.23, blue: 0.27)
    private let honey = Color(red: 0.76, green: 0.49, blue: 0.37)
    private let teal = Color(red: 0.30, green: 0.45, blue: 0.45)
    private let moonlight = Color(red: 0.64, green: 0.68, blue: 0.85)

    var body: some View {
        let lighting = landscape.lighting
        Canvas { context, _ in
            var drawing = RoomDrawing(context: context)
            drawing.context.translateBy(x: -layout.bounds.minX, y: -layout.bounds.minY)
            drawShell(drawing, lighting: lighting)
            if style != .classic { decorate(drawing) }
            drawWindow(drawing)
            drawWindowLight(drawing, lighting: lighting)
            drawRug(furniture(in: drawing, at: .rug))
            drawDesk(furniture(in: drawing, at: .desk))
            drawBookshelf(furniture(in: drawing, at: .bookshelf))
            drawCouch(furniture(in: drawing, at: .couch))
            drawWindowSeat(furniture(in: drawing, at: .windowSeat))
            if style != .classic { props(furniture(in: drawing, at: .bookshelf)) }
        }
        .accessibilityHidden(true)
    }

    private func furniture(in canvas: RoomDrawing, at spot: CharacterSpot) -> RoomDrawing {
        var drawing = canvas
        let foot = layout.characterFoot(at: spot)
        drawing.context.translateBy(x: foot.x, y: foot.y)
        drawing.context.scaleBy(x: layout.scale, y: layout.scale)
        return drawing
    }

    private func drawShell(_ d: RoomDrawing, lighting: RoomLighting) {
        let p = RoomDrawing.point
        let b = layout.bounds
        let seam = layout.floorLine
        let depth = b.maxY - seam
        let panelTop = seam - 28 * layout.scale
        d.rect(b.minX, b.minY, b.width, seam - b.minY, lighting.wall)
        d.rect(b.minX, b.minY, b.width, 5 * layout.scale, wine)
        d.rect(b.minX, panelTop, b.width, seam - panelTop, wine.opacity(0.72))
        d.rect(b.minX, panelTop, b.width, 2 * layout.scale, lilac.opacity(0.56))
        d.rect(b.minX, seam, b.width, depth, lighting.floor)
        d.rect(b.minX, seam - 6 * layout.scale, b.width, 7 * layout.scale, .black.opacity(0.30))

        for step in 0..<8 {
            let x = b.minX + b.width * CGFloat(step) / 8
            d.rect(x, panelTop + 3 * layout.scale, 2 * layout.scale, seam - panelTop - 6 * layout.scale, shadow)
        }
        for fraction in [0.17, 0.38, 0.65, 0.96] as [CGFloat] {
            let y = seam + fraction * depth
            d.line([p(b.minX, y), p(b.maxX, y)], .black.opacity(0.19))
            d.line([p(b.minX, y + 2), p(b.maxX, y + 2)], honey.opacity(0.17))
        }
        for fraction in [0.07, 0.24, 0.41, 0.60, 0.77, 0.93] as [CGFloat] {
            let x = b.minX + b.width * fraction
            d.line([p(x, seam), p(b.midX + (x - b.midX) * 1.72, b.maxY)], .black.opacity(0.16))
        }
    }

    private func drawWindow(_ canvas: RoomDrawing) {
        var d = canvas
        let window = layout.window
        d.context.translateBy(x: window.minX, y: window.minY)
        d.context.scaleBy(x: window.width / 120, y: window.height / 96)
        let p = RoomDrawing.point
        d.rect(3, 6, 120, 96, shadow, radius: 8)
        d.rect(-3, -4, 126, 6, honey, radius: 2)
        d.rect(0, 0, 120, 96, oak, radius: 7)
        landscape.draw(d)
        d.rect(58, 6, 4, 84, oak)
        d.rect(6, 55, 108, 4, oak)
        d.polygon([p(3, 3), p(21, 3), p(19, 40), p(12, 61), p(3, 63)], wine)
        d.polygon([p(99, 3), p(117, 3), p(117, 63), p(108, 61), p(101, 40)], wine)
        d.rect(-6, 92, 132, 6, honey, radius: 2)
    }

    private func drawWindowLight(_ d: RoomDrawing, lighting: RoomLighting) {
        let p = RoomDrawing.point
        let sill = layout.window.midX
        let seam = layout.floorLine
        let beam = min(layout.window.width * 0.78, 152 * layout.scale)
        let drift = CGFloat((landscape.solar ?? 0.24) - 0.65) * 1.8 * beam
        d.rect(layout.bounds.minX, layout.bounds.minY, layout.bounds.width, layout.bounds.height,
               Color(red: 0.09, green: 0.14, blue: 0.26).opacity(landscape.cover * 0.24))
        let w = layout.window
        d.polygon([p(w.minX, w.maxY), p(w.maxX, w.maxY), p(sill + beam * 0.40, seam),
                   p(sill - beam * 0.40, seam)], lighting.glow.opacity(landscape.beam * 0.42))
        let depth = min(layout.bounds.maxY - seam, 135 * layout.scale)
        d.polygon(
            [p(sill - beam * 0.40, seam), p(sill + beam * 0.40, seam),
             p(sill + drift + beam * 0.62, seam + depth), p(sill + drift - beam * 0.62, seam + depth)],
            lighting.glow.opacity(landscape.beam)
        )
    }

    private func drawRug(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        d.oval(-82, -22, 228, 48, shadow)
        d.oval(-84, -25, 228, 48, wine)
        d.oval(-77, -22, 214, 42, honey.opacity(0.73))
        d.oval(-72, -19, 204, 36, wine)
        d.oval(-56, -14, 172, 26, lilac.opacity(0.48))
        for x in stride(from: -28, through: 88, by: 29) {
            let x = CGFloat(x)
            d.polygon([p(x - 6, -1), p(x, -5), p(x + 6, -1), p(x, 3)], RoomDrawing.cream.opacity(0.51))
        }
    }

    private func drawDesk(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        d.oval(-55, -5, 115, 22, shadow)
        if lampIsOn {
            d.oval(-55, -83, 111, 115, RoomDrawing.gold.opacity(0.07))
            d.polygon([p(-40, -66), p(-19, -66), p(25, -14), p(-56, -14)], RoomDrawing.gold.opacity(0.12))
        }
        d.rect(-25, -57, 52, 58, wine, radius: 8)
        d.rect(-21, -53, 44, 37, lilac, radius: 6)
        d.rect(-17, -17, 34, 19, plum, radius: 4)
        d.rect(-52, -18, 8, 25, oak, radius: 2)
        d.rect(43, -18, 8, 25, oak, radius: 2)
        d.rect(-57, -24, 112, 11, honey, radius: 3)
        d.rect(-52, -23, 102, 2, RoomDrawing.cream.opacity(0.36))
        d.rect(-52, -27, 26, 4, plum, radius: 2)
        d.line([p(-47, -26), p(-47, -59), p(-35, -69)], honey, width: 3)
        d.polygon([p(-45, -65), p(-39, -76), p(-24, -76), p(-18, -65)], lampIsOn ? RoomDrawing.gold : honey)
        d.rect(28, -30, 19, 5, teal, radius: 1)
        d.rect(31, -34, 17, 4, RoomDrawing.cream.opacity(0.77), radius: 1)
    }

    private func drawBookshelf(_ d: RoomDrawing) {
        d.oval(-15, -23, 32, 12, shadow)
        d.rect(-16, -68, 32, 43, oak, radius: 2)
        d.rect(-14, -65, 28, 30, plum)
        for (index, color) in [teal, honey, lilac, RoomDrawing.cream, wine].enumerated() {
            d.rect(-12 + CGFloat(index) * 5, index.isMultiple(of: 2) ? -62 : -59, 4, index.isMultiple(of: 2) ? 25 : 22, color)
        }
        d.rect(-18, -37, 36, 4, honey, radius: 1)
        d.rect(-15, -33, 30, 6, wine)
    }

    private func drawCouch(_ d: RoomDrawing) {
        d.oval(-50, -4, 104, 22, shadow)
        d.rect(-35, -2, 7, 9, oak, radius: 2)
        d.rect(28, -2, 7, 9, oak, radius: 2)
        d.rect(-44, -58, 88, 57, wine, radius: 11)
        d.rect(-39, -53, 78, 36, lilac, radius: 8)
        d.rect(-37, -15, 74, 13, lilac, radius: 4)
        d.rect(-37, -10, 74, 10, wine, radius: 3)
        d.rect(-49, -26, 13, 25, wine, radius: 5)
        d.rect(36, -26, 13, 25, wine, radius: 5)
        d.rect(-47, -26, 10, 5, lilac, radius: 2)
        d.rect(37, -26, 10, 5, lilac, radius: 2)
        d.rect(18, -42, 20, 17, teal, radius: 4)
        d.rect(21, -40, 14, 2, moonlight.opacity(0.40))
    }

    private func drawWindowSeat(_ d: RoomDrawing) {
        d.oval(-44, -3, 90, 18, shadow)
        d.rect(-42, -37, 84, 35, oak, radius: 4)
        d.rect(-39, -34, 78, 17, teal, radius: 3)
        d.rect(-43, -17, 86, 9, honey, radius: 3)
        d.rect(-40, -18, 80, 5, moonlight, radius: 2)
        d.rect(-39, -8, 78, 7, oak)
        d.rect(-34, -5, 7, 12, oak, radius: 2)
        d.rect(27, -5, 7, 12, oak, radius: 2)
        d.rect(10, -38, 26, 19, RoomDrawing.cream, radius: 5)
        d.rect(16, -17, 22, 24, lilac, radius: 2)
        d.rect(18, 1, 18, 2, moonlight.opacity(0.75))
        d.rect(18, 5, 18, 2, moonlight.opacity(0.75))
    }
}

struct RoomDeskEdge: View {
    let layout: RoomLayout

    var body: some View {
        let scale = layout.scale
        let foot = layout.characterFoot(at: .desk)
        Canvas { context, _ in
            var drawing = RoomDrawing(context: context)
            drawing.context.scaleBy(x: scale, y: scale)
            drawing.rect(0, 0, 112, 7, RoomDrawing.wood, radius: 2)
            drawing.rect(2, 0, 108, 2, RoomDrawing.rust, radius: 1)
        }
        .frame(width: 112 * scale, height: 7 * scale)
        .position(x: foot.x - scale, y: foot.y - 15.5 * scale)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private extension RoomBackdrop {
    func decorate(_ d: RoomDrawing) {
        let b = layout.bounds
        let seam = layout.floorLine
        let s = layout.scale
        let p = RoomDrawing.point
        let trim = style.trim
        let accent = style.accent
        d.rect(b.minX, b.minY, b.width, seam - b.minY, trim.opacity(0.43))
        d.rect(b.minX, seam, b.width, b.maxY - seam, trim.opacity(0.30))
        switch style {
        case .terminal:
            // Metal cladding, warning stripes and a runway down the aisle.
            for i in 0...10 {
                d.rect(b.minX + b.width * CGFloat(i) / 10, b.minY, 2, seam - b.minY, Color.black.opacity(0.16))
            }
            d.rect(b.minX, seam - 24 * s, b.width, 11 * s, trim)
            for i in 0..<24 {
                let x = b.minX + b.width * CGFloat(i) / 24
                d.line([p(x, seam - 23*s), p(x - 7*s, seam - 14*s)], accent, width: 4*s)
                d.rect(x, seam + 85*s, b.width / 42, 3*s, accent.opacity(0.76))
            }
        case .notes:
            // String of hanging postcards.
            let y = layout.board.maxY + 11*s
            var previous = p(b.minX, y)
            for i in 1...12 {
                let x = b.minX + b.width * CGFloat(i) / 12
                let next = p(x, y + sin(CGFloat(i) * .pi / 12) * 14*s)
                d.line([previous, next], oak, width: 2*s)
                if i.isMultiple(of: 2) {
                    d.rect(x - 10*s, next.y, 20*s, 22*s, RoomDrawing.cream)
                    d.rect(x - 8*s, next.y + 2*s, 16*s, 14*s, [teal, lilac, wine][i / 2 % 3])
                    d.rect(x - 2*s, next.y - 2*s, 4*s, 7*s, honey)
                }
                previous = next
            }
        case .guild:
            // Stone wall and swallowtail banners.
            let step = max(18, 29*s)
            for row in 0..<Int(max(0, seam - b.minY) / step) {
                let y = b.minY + CGFloat(row) * step
                d.rect(b.minX, y, b.width, 2, shadow)
                for col in 0...Int(b.width / (step * 2)) {
                    d.rect(b.minX + step * CGFloat(col * 2 + row % 2), y, 2, step, shadow)
                }
            }
            for x in [layout.clock.midX, layout.window.midX] {
                let y = (x == layout.clock.midX ? layout.clock.maxY : layout.window.maxY) + 11*s
                let h = min(80*s, seam - y)
                guard h > 22*s else { continue }
                d.polygon([p(x - 18*s,y), p(x + 18*s,y), p(x + 18*s,y + h), p(x,y + h - 12*s),
                           p(x - 18*s,y + h)], trim)
                d.rect(x - 23*s, y, 46*s, 4*s, accent, radius: 2)
                d.polygon([p(x,y + 7*s), p(x + 7*s,y + 16*s), p(x,y + 24*s), p(x - 7*s,y + 16*s)], accent)
            }
        case .focus:
            // Dark acoustic panels and recessed light strips.
            d.rect(b.minX, b.minY, b.width, seam - b.minY, style.surface.opacity(0.50))
            for i in 0..<30 {
                let x = b.minX + b.width * CGFloat(i) / 30
                d.rect(x, b.minY, 3*s, seam - b.minY, trim.opacity(0.55))
            }
            for y in [seam - 12*s, layout.board.maxY + 8*s] {
                d.rect(b.minX, y - 4*s, b.width, 10*s, accent.opacity(0.16))
                d.rect(b.minX, y, b.width, 2*s, accent)
            }
        case .magnets:
            // Garden studio with trailing vines and brass rails.
            for i in 0..<12 {
                let x = b.minX + (CGFloat(i) + 0.4) * b.width / 12
                let length = CGFloat((i * 17) % 5 + 2) * 9*s
                d.rect(x, b.minY, 2*s, length, teal)
                for j in 1...Int(length / (9*s)) {
                    d.oval(x + (j.isMultiple(of: 2) ? -8 : 1)*s, b.minY + CGFloat(j)*9*s, 10*s, 6*s,
                           j.isMultiple(of: 2) ? accent : RoomDrawing.leaf)
                }
            }
            d.rect(b.minX, seam - 30*s, b.width, 3*s, RoomDrawing.gold)
        case .classic: break
        }
    }

    func props(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        switch style {
        case .terminal:
            d.rect(-7, -85, 14, 17, plum, radius: 2)
            d.rect(-16, -86, 32, 20, style.accent, radius: 5)
            for x: CGFloat in [-10, 7] { d.rect(x, -85, 3, 19, oak) }
            d.line([p(-5,-86),p(-5,-92),p(5,-92),p(5,-86)], plum, width: 3)
        case .notes:
            for i in 0..<3 {
                let x = CGFloat(i * 10 - 14)
                d.rect(x, -92, 9, 23, [RoomDrawing.gold, lilac, teal][i], radius: 2)
                d.rect(x, -82, 9, 7, RoomDrawing.cream)
            }
        case .guild:
            d.rect(-18,-91,36,24, oak, radius: 6)
            d.rect(-18,-81,36,3, style.accent)
            d.rect(-4,-83,8,9, style.accent, radius: 2)
            for x: CGFloat in [-14, 10] { d.rect(x,-90,4,23, honey) }
        case .focus:
            d.rect(-18,-96,36,27, plum, radius: 4)
            for i in 0..<7 {
                let h = CGFloat((i * 7) % 16 + 3)
                d.rect(CGFloat(i*4-13),-74-h,2,h, style.accent)
            }
        case .magnets:
            for i in -2...2 {
                let x = CGFloat(i*7)
                d.line([p(0,-76), p(x,-98 + abs(x))], RoomDrawing.leaf, width: 2)
                d.oval(x-5, -106 + abs(x), 11, 15, style.accent)
            }
            d.rect(-10,-82,20,14, RoomDrawing.rust, radius: 3)
        case .classic: break
        }
    }
}
