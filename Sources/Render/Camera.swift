import CoreGraphics
import simd

/// What part of the world is on screen. `zoom` = screen points per world unit.
public struct Camera {
    public var center = SIMD2<Float>(0, 0)
    public var zoom: Float = 1
    public static let minZoom: Float = 0.05
    public static let maxZoom: Float = 30

    public init() {}

    /// Whole world in view.
    public mutating func fit(world: SIMD2<Float>, view: CGSize) {
        guard view.width > 0, view.height > 0 else { return }
        center = world / 2
        zoom = min(Float(view.width) / world.x, Float(view.height) / world.y) * 0.98
    }

    /// View point (origin top-left, points) → world.
    public func toWorld(_ p: CGPoint, view: CGSize) -> SIMD2<Float> {
        center + SIMD2(Float(p.x - view.width / 2), Float(p.y - view.height / 2)) / zoom
    }

    /// Zoom by `factor`, keeping the world point under `anchor` where it is.
    public mutating func zoom(by factor: Float, at anchor: CGPoint, view: CGSize) {
        let before = toWorld(anchor, view: view)
        zoom = min(Camera.maxZoom, max(Camera.minZoom, zoom * factor))
        let after = toWorld(anchor, view: view)
        center += before - after
    }

    /// Move by a screen-space delta (points).
    public mutating func pan(by delta: CGSize) {
        center -= SIMD2(Float(delta.width), Float(delta.height)) / zoom
    }

    /// Visible world rectangle (minX, minY, maxX, maxY).
    public func visible(view: CGSize) -> SIMD4<Float> {
        let half = SIMD2(Float(view.width), Float(view.height)) / (2 * zoom)
        return SIMD4(center.x - half.x, center.y - half.y, center.x + half.x, center.y + half.y)
    }
}
