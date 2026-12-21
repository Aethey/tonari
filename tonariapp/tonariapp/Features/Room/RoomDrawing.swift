import CoreGraphics
import SwiftUI

struct RoomDrawing {
    var context: GraphicsContext

    static let ink = Color(red: 0.18, green: 0.22, blue: 0.24)
    static let wall = Color(red: 0.16, green: 0.22, blue: 0.29)
    static let floor = Color(red: 0.22, green: 0.32, blue: 0.34)
    static let gold = Color(red: 0.99, green: 0.73, blue: 0.40)
    static let cream = Color(red: 0.99, green: 0.89, blue: 0.70)
    static let wood = Color(red: 0.60, green: 0.35, blue: 0.26)
    static let leaf = Color(red: 0.46, green: 0.63, blue: 0.52)
    static let rust = Color(red: 0.80, green: 0.44, blue: 0.33)

    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color, radius: CGFloat = 0) {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
    }

    func oval(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
        context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: width, height: height)), with: .color(color))
    }

    func polygon(_ points: [CGPoint], _ color: Color) {
        context.fill(path(points, closed: true), with: .color(color))
    }

    func line(_ points: [CGPoint], _ color: Color, width: CGFloat = 1) {
        context.stroke(path(points), with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func path(_ points: [CGPoint], closed: Bool = false) -> Path {
        var path = Path()
        path.addLines(points)
        if closed { path.closeSubpath() }
        return path
    }

    nonisolated static func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
}
