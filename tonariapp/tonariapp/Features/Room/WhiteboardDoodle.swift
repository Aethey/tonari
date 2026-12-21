import SwiftUI

struct WhiteboardDoodle: View {
    enum Kind: CaseIterable { case coffee, moon, sprout }
    let kind: Kind

    var body: some View {
        Canvas { context, size in
            var pen = RoomDrawing(context: context)
            pen.context.scaleBy(x: size.width / 40, y: size.height / 32)
            let p = RoomDrawing.point
            let ink = WhiteboardSketch.ink.opacity(0.76)
            switch kind {
            case .coffee:
                pen.line([p(7, 15), p(26, 14), p(25, 22), p(22, 25), p(12, 25.5), p(8, 22), p(7, 15)], ink, width: 1.6)
                pen.line([p(26, 16), p(31, 15.5), p(33, 18), p(31, 21), p(25, 22)], ink, width: 1.4)
                pen.line([p(12, 11), p(15, 9), p(12.5, 6), p(15, 3)], ink)
                pen.line([p(21, 11), p(23, 8.5), p(20.5, 5.5), p(23, 2.5)], ink)
                pen.line([p(4, 28), p(17, 29), p(32, 27.5)], ink, width: 1.3)
            case .moon:
                pen.line([p(23, 4), p(18, 8), p(17, 13), p(19, 19), p(23, 22), p(29, 22),
                          p(24, 27), p(18, 28.5), p(11, 26), p(7, 21), p(6, 14), p(10, 8), p(16, 4.5), p(23, 4)], ink, width: 1.6)
                pen.line([p(31, 7), p(31.5, 14)], ink, width: 1.2)
                pen.line([p(28, 11), p(35, 10)], ink, width: 1.2)
                pen.oval(33, 20, 2, 2, ink)
            case .sprout:
                pen.line([p(20, 26), p(19, 21), p(20, 15), p(22, 11)], ink, width: 1.5)
                pen.line([p(20, 17), p(24, 9), p(31, 5), p(34, 5), p(31, 12), p(26, 16), p(20, 17)], ink, width: 1.4)
                pen.line([p(19, 21), p(13, 20), p(8, 15), p(7, 10), p(13, 10.5), p(17, 14), p(19, 21)], ink, width: 1.4)
                pen.line([p(10, 28), p(17, 27), p(24, 27.5), p(29, 26.5)], ink)
            }
        }
        .rotationEffect(.degrees(-7))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
