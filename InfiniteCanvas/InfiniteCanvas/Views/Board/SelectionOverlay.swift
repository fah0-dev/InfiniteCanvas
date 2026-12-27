import UIKit

/// Selection outlines, handles and the marquee, drawn above the board with shape layers. Selecting
/// and dragging a marquee therefore never repaints the ink underneath.
final class SelectionOverlay: UIView {
    private let marquee = CAShapeLayer()
    private let outlines = CAShapeLayer()
    private let groupBox = CAShapeLayer()
    private let rotateLine = CAShapeLayer()
    private let handles = CAShapeLayer()
    private let rotateDot = CAShapeLayer()
    private let correctionLasso = CAShapeLayer()
    private var isClear = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        for shape in [marquee, outlines, groupBox, rotateLine, handles, rotateDot, correctionLasso] {
            shape.fillColor = nil
            layer.addSublayer(shape)
        }
        marquee.lineWidth = 1.5
        groupBox.lineWidth = 1
        groupBox.lineDashPattern = [5, 4]
        rotateLine.lineWidth = 1
        handles.lineWidth = 1.5
        handles.fillColor = UIColor.white.cgColor
        correctionLasso.lineWidth = 2.2
        correctionLasso.lineDashPattern = [7, 5]
        correctionLasso.lineCap = .round
        correctionLasso.lineJoin = .round
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(
        selected: [BoardElement],
        marqueeWorld: CGRect?,
        lassoScreenPoints: [CGPoint] = [],
        camera: Camera,
        isDark: Bool
    ) {
        if selected.isEmpty, marqueeWorld == nil, lassoScreenPoints.isEmpty {
            guard !isClear else { return }
            isClear = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for shape in [marquee, outlines, groupBox, rotateLine, handles, rotateDot, correctionLasso] { shape.path = nil }
            CATransaction.commit()
            return
        }
        isClear = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let color = Theme.selectionColor(isDark: isDark)
        marquee.path = marqueeWorld.map { CGPath(rect: camera.screenRect(for: $0), transform: nil) }
        marquee.fillColor = color.withAlphaComponent(0.12).cgColor
        marquee.strokeColor = color.cgColor

        if lassoScreenPoints.count >= 2 {
            let lassoPath = CGMutablePath()
            lassoPath.move(to: lassoScreenPoints[0])
            for pt in lassoScreenPoints.dropFirst() {
                lassoPath.addLine(to: pt)
            }
            lassoPath.closeSubpath()
            correctionLasso.path = lassoPath
            correctionLasso.strokeColor = color.cgColor
            correctionLasso.fillColor = color.withAlphaComponent(0.10).cgColor
        } else {
            correctionLasso.path = nil
        }

        guard let positions = CanvasGeometry.handlePositions(for: selected, camera: camera) else {
            for shape in [outlines, groupBox, rotateLine, handles, rotateDot] { shape.path = nil }
            return
        }
        let single = selected.count == 1 ? selected.first : nil
        let hasLocked = selected.contains(where: \.isLocked)

        // Outline of each selected element, the same thickness at any zoom.
        let outlinePath = CGMutablePath()
        for element in selected {
            outlinePath.addLines(between: CanvasGeometry.corners(of: element).map { camera.screenPoint(for: $0) })
            outlinePath.closeSubpath()
        }
        outlines.path = outlinePath
        outlines.lineWidth = single == nil ? 1 : 1.5
        outlines.lineDashPattern = hasLocked ? [6, 4] : nil
        outlines.strokeColor = color.withAlphaComponent(single == nil ? 0.45 : 0.9).cgColor

        let box = CanvasGeometry.boundingBox(of: selected)
        groupBox.path = single == nil ? box.map { CGPath(rect: camera.screenRect(for: $0), transform: nil) } : nil
        groupBox.strokeColor = color.withAlphaComponent(0.7).cgColor

        let handlePath = CGMutablePath()
        let linePath = CGMutablePath()
        let dotPath = CGMutablePath()
        if let rotate = positions.rotate {
            if let single {
                let top = CGPoint(x: single.frame.width / 2, y: 0)
                linePath.move(to: camera.screenPoint(for: CanvasGeometry.worldPoint(fromLocal: top, in: single)))
            } else if let box {
                linePath.move(to: camera.screenPoint(for: CGPoint(x: box.midX, y: box.minY)))
            } else {
                linePath.move(to: rotate)
            }
            linePath.addLine(to: rotate)
            let circle = CGRect(x: rotate.x - 7, y: rotate.y - 7, width: 14, height: 14)
            handlePath.addEllipse(in: circle)
            dotPath.addEllipse(in: circle.insetBy(dx: 3.85, dy: 3.85))
        }
        if let single, single.supportsCornerResize {
            for (_, point) in positions.corners {
                handlePath.addRoundedRect(
                    in: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9),
                    cornerWidth: 2.5,
                    cornerHeight: 2.5
                )
            }
        }
        rotateLine.path = linePath
        rotateLine.strokeColor = color.withAlphaComponent(0.6).cgColor
        handles.path = handlePath
        handles.strokeColor = color.cgColor
        rotateDot.path = dotPath
        rotateDot.fillColor = color.cgColor
    }
}
