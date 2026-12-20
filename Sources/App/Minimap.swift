import SwiftUI

/// Whole-world overview: biome map, creature dots (family colour), the camera's viewport.
/// Click or drag to move the camera there.
struct Minimap: View {
    @ObservedObject var controller: SimController
    static let width: CGFloat = 240

    var body: some View {
        let world = controller.worldSize
        let height = Self.width * CGFloat(world.y / world.x)
        TimelineView(.animation(minimumInterval: 1.0 / 20)) { _ in
            Canvas { ctx, size in draw(&ctx, size, world) }
        }
        .frame(width: Self.width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.25), lineWidth: 1))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            let p = SIMD2(Float(g.location.x / Self.width) * world.x, Float(g.location.y / height) * world.y)
            controller.lookAt(pointwiseMin(pointwiseMax(p, .zero), world))
        })
        .padding(10)
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize, _ world: SIMD2<Float>) {
        let sx = size.width / CGFloat(world.x)
        let sy = size.height / CGFloat(world.y)
        if let img = controller.mapImage {
            ctx.draw(Image(decorative: img, scale: 1), in: CGRect(origin: .zero, size: size))
        }
        let d = controller.dots
        for i in 0 ..< d.x.count {
            let x = CGFloat(d.x[i]) * sx - 1
            let y = CGFloat(d.y[i]) * sy - 1
            let color = Color(hue: Double(d.hue[i].truncatingRemainder(dividingBy: 360)) / 360, saturation: 0.75, brightness: 1)
            ctx.fill(Path(CGRect(x: x, y: y, width: 2.2, height: 2.2)), with: .color(color))
        }
        if let r = controller.renderer {
            let v = r.camera.visible(view: r.viewSize)
            let rect = CGRect(x: CGFloat(v.x) * sx, y: CGFloat(v.y) * sy,
                              width: CGFloat(v.z - v.x) * sx, height: CGFloat(v.w - v.y) * sy)
            ctx.stroke(Path(rect.intersection(CGRect(origin: .zero, size: size))), with: .color(.white), lineWidth: 1)
        }
    }
}
