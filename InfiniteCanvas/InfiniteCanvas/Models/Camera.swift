import CoreGraphics
import Foundation

/// The viewport onto the infinite canvas.
///
/// `origin` is the world coordinate shown at the viewport's top-left corner and `zoom` is the number
/// of screen points per world unit. Everything on screen (ink, shapes, selection, hit testing) goes
/// through this one transform, so the canvas has no bounds in any direction.
struct Camera: Codable, Equatable {
    var origin: CGPoint = .zero
    var zoom: CGFloat = 1

    static let minZoom: CGFloat = 0.1
    static let maxZoom: CGFloat = 8

    func screenPoint(for world: CGPoint) -> CGPoint {
        CGPoint(x: (world.x - origin.x) * zoom, y: (world.y - origin.y) * zoom)
    }

    func worldPoint(for screen: CGPoint) -> CGPoint {
        CGPoint(x: screen.x / zoom + origin.x, y: screen.y / zoom + origin.y)
    }

    func screenRect(for world: CGRect) -> CGRect {
        CGRect(
            x: (world.minX - origin.x) * zoom,
            y: (world.minY - origin.y) * zoom,
            width: world.width * zoom,
            height: world.height * zoom
        )
    }

    func visibleWorldRect(in viewport: CGSize) -> CGRect {
        CGRect(
            x: origin.x,
            y: origin.y,
            width: viewport.width / zoom,
            height: viewport.height / zoom
        )
    }

    mutating func pan(byScreen delta: CGSize) {
        origin.x -= delta.width / zoom
        origin.y -= delta.height / zoom
    }

    mutating func zoom(by factor: CGFloat, around screenPoint: CGPoint) {
        let anchor = worldPoint(for: screenPoint)
        let target = min(max(zoom * factor, Self.minZoom), Self.maxZoom)
        guard target != zoom else { return }
        zoom = target
        origin = CGPoint(x: anchor.x - screenPoint.x / target, y: anchor.y - screenPoint.y / target)
    }

    /// Applies this camera to a Core Graphics context so drawing can happen in world coordinates.
    func apply(to context: CGContext) {
        context.translateBy(x: -origin.x * zoom, y: -origin.y * zoom)
        context.scaleBy(x: zoom, y: zoom)
    }
}
