import CoreGraphics
import Foundation

/// Builds a coordinate plane, with optional function curves, out of ordinary grouped board elements.
enum GraphBuilder {
    struct Curve {
        var label: String
        var function: FunctionPlot.Function
        var color: RGBAColor
    }

    static let side: CGFloat = 440

    static func elements(center: CGPoint, range: Int, curves: [Curve]) -> [BoardElement] {
        let half = side / 2
        let scale = half / CGFloat(range)
        let gridStep = range <= 10 ? 1 : 2
        let labelStep = range <= 5 ? 1 : (range <= 10 ? 2 : 4)

        func world(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: center.x + CGFloat(x) * scale, y: center.y - CGFloat(y) * scale)
        }

        func line(_ tool: BoardTool, _ start: CGPoint, _ end: CGPoint, width: CGFloat, opacity: Double) -> BoardElement {
            var style = ElementStyle.shape(stroke: Palette.ink, fill: nil, width: width)
            style.opacity = opacity
            return CanvasGeometry.makeElement(tool: tool, from: start, to: end, style: style)
        }

        func label(_ text: String, at point: CGPoint, color: RGBAColor = Palette.ink, size: CGFloat = 12) -> BoardElement {
            let box = TextLayout.size(of: text, fontSize: size)
            let frame = CGRect(x: point.x - box.width / 2, y: point.y - box.height / 2, width: box.width, height: box.height)
            return BoardElement(kind: .text, frame: frame, style: .text(color: color, fontSize: size), text: text)
        }

        var result: [BoardElement] = []
        for value in stride(from: -range, through: range, by: gridStep) where value != 0 {
            let offset = CGFloat(value) * scale
            result.append(line(.line, CGPoint(x: center.x + offset, y: center.y - half),
                               CGPoint(x: center.x + offset, y: center.y + half), width: 1, opacity: 0.15))
            result.append(line(.line, CGPoint(x: center.x - half, y: center.y + offset),
                               CGPoint(x: center.x + half, y: center.y + offset), width: 1, opacity: 0.15))
        }

        result.append(line(.arrow, CGPoint(x: center.x - half - 8, y: center.y),
                           CGPoint(x: center.x + half + 18, y: center.y), width: 2, opacity: 1))
        result.append(line(.arrow, CGPoint(x: center.x, y: center.y + half + 8),
                           CGPoint(x: center.x, y: center.y - half - 18), width: 2, opacity: 1))
        result.append(label("x", at: CGPoint(x: center.x + half + 30, y: center.y), size: 16))
        result.append(label("y", at: CGPoint(x: center.x, y: center.y - half - 30), size: 16))
        result.append(label("0", at: CGPoint(x: center.x - 10, y: center.y + 11)))

        for value in stride(from: labelStep, through: range, by: labelStep) {
            for signed in [-value, value] {
                let offset = CGFloat(signed) * scale
                result.append(label("\(signed)", at: CGPoint(x: center.x + offset, y: center.y + 11)))
                result.append(label("\(signed)", at: CGPoint(x: center.x - 14, y: center.y - offset)))
            }
        }

        for (number, curve) in curves.enumerated() {
            var style = ElementStyle.pen(color: curve.color, width: 3)
            style.fill = nil
            for segment in FunctionPlot.segments(of: curve.function, range: Double(range)) {
                let points = segment.map { (point: world($0.x, $0.y), pressure: CGFloat(1)) }
                if let stroke = CanvasGeometry.strokeElement(worldPoints: points, style: style) {
                    result.append(stroke)
                }
            }
            var name = label(curve.label, at: .zero, color: curve.color, size: 16)
            name.frame.origin = CGPoint(x: center.x - half, y: center.y + half + 16 + CGFloat(number) * 24)
            result.append(name)
        }

        let group = UUID()
        for index in result.indices {
            result[index].groupID = group
        }
        return result
    }
}
