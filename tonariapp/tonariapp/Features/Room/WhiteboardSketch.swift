import CoreGraphics
import SwiftUI
import UIKit

struct WhiteboardSketch: View {
    static let ink = Color(red: 0.17, green: 0.15, blue: 0.13)
    static let enamel = Color(red: 0.986, green: 0.979, blue: 0.957)
    private static let hanziFont = UIFont(name: "HanziPenSC-W3", size: 14) != nil ? "HanziPenSC-W3" : "KaitiSC-Regular"
    private static let markerFont = UIFont(name: "MarkerFelt-Thin", size: 14) != nil ? "MarkerFelt-Thin" : "ChalkboardSE-Regular"

    let phase: BlackboardTask.Phase

    var body: some View {
        Canvas { context, size in
            var drawing = RoomDrawing(context: context)
            drawing.context.scaleBy(x: size.width / 26, y: size.height / 26)
            switch phase {
            case .thinking: drawBulb(drawing)
            case .callingTool: drawWrench(drawing)
            case .waiting: drawHand(drawing)
            case .reviewing: drawReview(drawing)
            case .working, .received: drawSpark(drawing)
            }
        }
        .accessibilityHidden(true)
    }

    private func drawBulb(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        let ink = Self.ink
        d.line([p(10, 19), p(9, 15), p(6.5, 12), p(7, 8), p(10, 5), p(14, 4.7), p(18, 7),
                p(19, 11), p(16, 15), p(14.5, 19), p(10, 19)], ink, width: 1.6)
        d.line([p(11, 15), p(10, 11.5), p(12.5, 13), p(15, 11), p(13.5, 15)], ink, width: 1.2)
        d.line([p(10.5, 21.5), p(14.6, 21)], ink, width: 1.6)
        d.line([p(11.1, 23.5), p(13.4, 23.2)], ink, width: 1.3)
        d.line([p(4.8, 7.5), p(2.8, 5.8)], ink, width: 1.2)
        d.line([p(4.8, 13), p(2.2, 13.5)], ink, width: 1.1)
        d.line([p(20.5, 6.1), p(22.1, 3.9)], ink, width: 1.2)
        d.line([p(21.4, 10.4), p(24, 9.6)], ink, width: 1.2)
    }

    private func drawWrench(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        let ink = Self.ink
        d.line([p(6, 22), p(3.5, 19.7), p(10.5, 12.4), p(10.1, 9), p(12, 5.5), p(16.8, 3.5),
                p(14.4, 8.1), p(17.7, 10.7), p(22, 7.7), p(20.8, 12.4), p(17.6, 15.2), p(14.6, 15),
                p(8.4, 22.8), p(6, 22)], ink, width: 1.65)
        d.line([p(6.4, 19.3), p(9, 16.6)], ink.opacity(0.58), width: 1)
        d.line([p(3, 10), p(5.3, 9.4)], ink, width: 1.2)
        d.line([p(4.4, 5), p(6.3, 6.6)], ink, width: 1.2)
    }

    private func drawHand(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        let ink = Self.ink
        d.line([p(8, 19), p(4.9, 14.5), p(5.6, 12.6), p(8.5, 14), p(8.3, 7), p(9.9, 6.1), p(11.4, 11),
                p(11.7, 4.8), p(13.4, 4.3), p(14, 10.4), p(15, 6), p(16.6, 6.2), p(16.7, 11.4), p(18.2, 9.2),
                p(19.6, 10.1), p(18.4, 16.4), p(15.4, 20), p(8, 19)], ink, width: 1.55)
        d.line([p(8, 19), p(7.4, 22.1), p(15, 23.3), p(15.4, 20)], ink, width: 1.35)
        d.line([p(4.5, 7.2), p(2.7, 5.4)], ink, width: 1.2)
        d.line([p(20, 4.9), p(21.6, 2.6)], ink, width: 1.2)
        d.line([p(21.5, 7), p(23.7, 6.1)], ink, width: 1.2)
    }

    private func drawReview(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        let ink = Self.ink
        d.line([p(14, 20), p(5.1, 20.8), p(4.2, 4.1), p(18, 3.4), p(19, 10)], ink, width: 1.5)
        d.line([p(7.8, 8), p(14.2, 7.3)], ink, width: 1.2)
        d.line([p(8.1, 11.5), p(12.5, 11.1)], ink, width: 1.2)
        d.line([p(8.4, 15), p(11.1, 14.9)], ink, width: 1.2)
        d.line([p(15.1, 17.9), p(13.2, 15.2), p(14, 12), p(17.2, 10.7), p(20.1, 11.9),
                p(21.1, 15.3), p(19.2, 18), p(15.1, 17.9)], ink, width: 1.5)
        d.line([p(19.7, 17.9), p(23.1, 22.6)], ink, width: 2.1)
    }

    private func drawSpark(_ d: RoomDrawing) {
        let p = RoomDrawing.point
        let ink = Self.ink
        d.line([p(13, 4), p(15.5, 10.5), p(21.6, 12.6), p(15, 15), p(12.4, 22),
                p(10.6, 15.2), p(4.7, 13), p(10.4, 10.8), p(13, 4)], ink, width: 1.55)
        d.line([p(4, 5.7), p(6.8, 8)], ink, width: 1.2)
        d.line([p(19.8, 20.5), p(22.6, 22.7)], ink, width: 1.2)
    }

    static func handwritten(_ text: String, size: CGFloat, relativeTo style: Font.TextStyle, language: AppLanguage) -> Font {
        let needsCJK = text.unicodeScalars.contains {
            (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0x20000...0x323AF).contains($0.value)
        }
        let needsJapanese = language == .japanese || text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        let name = needsCJK ? (needsJapanese ? "HiraMaruProN-W4" : hanziFont) : markerFont
        return .custom(name, size: size, relativeTo: style)
    }
}
