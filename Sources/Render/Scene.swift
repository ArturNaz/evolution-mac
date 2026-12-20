import Foundation
import simd
import Core

/// One drawable primitive. Must match `Shape` in Shaders.metal (80 bytes).
struct Shape {
    var p0: SIMD2<Float>
    var p1: SIMD2<Float>
    var size: SIMD2<Float>
    var angle: Float
    var kind: UInt32
    var fill: SIMD4<Float>
    var stroke: SIMD4<Float>
    var strokeWidth: Float

    static func ellipse(_ c: SIMD2<Float>, _ rx: Float, _ ry: Float, angle: Float = 0, fill: SIMD4<Float>,
                        stroke: SIMD4<Float> = .zero, strokeWidth: Float = 0) -> Shape {
        Shape(p0: c, p1: c, size: SIMD2(rx, ry), angle: angle, kind: 0, fill: fill, stroke: stroke, strokeWidth: strokeWidth)
    }

    static func circle(_ c: SIMD2<Float>, _ r: Float, fill: SIMD4<Float>, stroke: SIMD4<Float> = .zero, strokeWidth: Float = 0) -> Shape {
        ellipse(c, r, r, fill: fill, stroke: stroke, strokeWidth: strokeWidth)
    }

    /// Segment a→b with radius r0 at a and r1 at b (lines, limb bones, tail segments).
    static func capsule(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ r0: Float, _ r1: Float? = nil, fill: SIMD4<Float>) -> Shape {
        Shape(p0: a, p1: b, size: SIMD2(r0, r1 ?? r0), angle: 0, kind: 1, fill: fill, stroke: .zero, strokeWidth: 0)
    }
}

/// Visual toggles (UI flips them; the simulation never reads them).
public struct DrawOptions {
    public var rays = false
    public var energyBars = true

    public init() {}
}

/// Turns the simulation state into a list of shapes, back to front. Mirrors the browser version's look:
/// oval body with outline, highlight, lineage pattern and blinking eyes; two-segment limbs (leg ↔ fin by
/// width); a segmented tail with a travelling wave; a soft shadow; an energy bar.
/// Level of detail by on-screen size; everything outside the view is skipped.
final class SceneBuilder {
    private(set) var shapes: [Shape] = []
    var options = DrawOptions()

    /// Body-space → world for the creature being drawn.
    private var origin = SIMD2<Float>(0, 0)
    private var axisX = SIMD2<Float>(1, 0)
    private var axisY = SIMD2<Float>(0, 1)

    @inline(__always) private func w(_ x: Float, _ y: Float) -> SIMD2<Float> {
        origin + axisX * x + axisY * y
    }

    @inline(__always) private func add(_ s: Shape) { shapes.append(s) }

    func build(_ sim: Simulation, visible v: SIMD4<Float>, zoom: Float) {
        shapes.removeAll(keepingCapacity: true)
        let margin: Float = 40
        let minX = v.x - margin, minY = v.y - margin, maxX = v.z + margin, maxY = v.w + margin
        @inline(__always) func inView(_ x: Float, _ y: Float, _ r: Float) -> Bool {
            x + r >= minX && x - r <= maxX && y + r >= minY && y - r <= maxY
        }

        // Landscape
        let tiny = 0.35 / zoom // world size of a third of a pixel: skip anything smaller
        for f in sim.physics.features where inView(f.x, f.y, f.radius) {
            switch f.kind {
            case .trunk:
                add(.circle(SIMD2(f.x, f.y), f.radius,
                            fill: f.fruiting ? rgba(0x6B, 0x4A, 0x2B) : rgba(0x4E, 0x3A, 0x26),
                            stroke: rgba(0, 0, 0, 0.35), strokeWidth: min(1, f.radius * 0.3)))
            case .boulder:
                add(.circle(SIMD2(f.x, f.y), f.radius, fill: rgba(0x7A, 0x7A, 0x80)))
                add(.circle(SIMD2(f.x - f.radius * 0.25, f.y - f.radius * 0.25), f.radius * 0.6, fill: rgba(255, 255, 255, 0.08)))
            case .reed:
                guard zoom > 0.6 else { continue }
                let color = rgba(150, 170, 90, 0.7)
                add(.capsule(SIMD2(f.x - 1.5, f.y + 2.5), SIMD2(f.x, f.y - 3), 0.5, fill: color))
                add(.capsule(SIMD2(f.x + 1.5, f.y + 2.5), SIMD2(f.x + 0.5, f.y - 2.5), 0.5, fill: color))
            }
        }

        // Food
        let food = sim.foodPool
        let fx = food.x.base, fy = food.y.base, fr = food.radius.base, fk = food.kind.base, alive = food.alive.base
        if 2.5 >= tiny {
            for i in 0 ..< food.slots where alive[i] && inView(fx[i], fy[i], fr[i]) {
                let def = FOOD_KINDS[Int(fk[i])]
                add(.circle(SIMD2(fx[i], fy[i]), fr[i], fill: withAlpha(def.color, 1)))
            }
        }

        // Creatures
        let c = sim.creatures.refs()
        for i in 0 ..< sim.creatures.count where inView(c.posX[i], c.posY[i], c.radius[i] * 4) {
            drawCreature(c, i, zoom: zoom)
        }
    }

    // MARK: - Creature

    private func drawCreature(_ c: CreatureRefs, _ i: Int, zoom: Float) {
        let r = c.radius[i]
        let onScreen = r * zoom
        let energy = max(0, min(1, c.energy[i] / c.maxEnergy[i]))
        let alpha = 0.35 + 0.65 * energy // fades as energy drops
        let hue = c.hue[i]
        let pos = SIMD2(c.posX[i], c.posY[i])

        if options.energyBars && onScreen >= 1.5 { drawEnergyBar(pos, r, energy) }

        if onScreen < 1.5 {
            add(.circle(pos, r, fill: hsla(hue, 0.7, 0.55, alpha)))
            return
        }

        // Shadow: light from the top-left, so it falls to the bottom-right whatever the facing
        add(.ellipse(pos + SIMD2(r * 0.3, r * 0.4), r * 1.25, r * 0.95, fill: SIMD4(0, 0, 0, 0.22 * alpha)))

        let a = c.angle[i]
        origin = pos
        axisX = SIMD2(cos(a), sin(a))
        axisY = SIMD2(-sin(a), cos(a))

        drawLimbs(c, i, alpha: alpha, zoom: zoom)

        if options.rays {
            let genes = c.rayGenes + i * MAX_RAYS, hits = c.rayHit + i * MAX_RAYS, lengths = c.rayLength + i * MAX_RAYS
            let color = hsla(hue, 0.85, 0.6, 0.25)
            for k in 0 ..< MAX_RAYS where lengths[k] > 0 {
                let d = hits[k] > 0 ? hits[k] : lengths[k]
                let ra = genes[k].angle
                add(.capsule(pos, w(cos(ra) * d, sin(ra) * d), 0.25 / zoom + 0.15, fill: color))
            }
        }

        drawBody(c, i, r: r, hue: hue, alpha: alpha, onScreen: onScreen)
    }

    /// Game-style bar above the creature: green when full → yellow → red when starving.
    private func drawEnergyBar(_ pos: SIMD2<Float>, _ r: Float, _ fraction: Float) {
        let width = max(10, r * 2.4)
        let y = pos.y - r * 1.7 - 4
        let left = pos.x - width / 2
        add(.capsule(SIMD2(left, y), SIMD2(left + width, y), 1.5, fill: SIMD4(0, 0, 0, 0.55)))
        if fraction > 0 {
            add(.capsule(SIMD2(left, y), SIMD2(left + width * fraction, y), 1, fill: hsla(fraction * 120, 0.85, 0.5)))
        }
    }

    /// Oval body with outline, a soft highlight, a lineage pattern and eyes looking forward.
    private func drawBody(_ c: CreatureRefs, _ i: Int, r: Float, hue: Float, alpha: Float, onScreen: Float) {
        // Breathing: a slow, slight swell, stronger when resting
        let id = Float(c.uid[i] % 1000)
        let age = c.age[i]
        let breath = 1 + 0.035 * (1 - c.throttle[i]) * sin(age * 0.07 + id)
        let a = c.angle[i]
        add(.ellipse(w(-r * 0.05, 0), r * 1.2 * breath, r * 0.88 * breath, angle: a,
                     fill: hsla(hue, 0.62, 0.5, alpha),
                     stroke: hsla(hue, 0.6, 0.24, alpha), strokeWidth: max(0.6, r * 0.1)))
        guard onScreen >= 5 else { return }

        drawPattern(hue: hue, r: r, alpha: alpha)

        // Highlight on the back (light from the top-left)
        add(.ellipse(w(-r * 0.1, -r * 0.25), r * 0.7, r * 0.38, angle: a, fill: hsla(hue, 0.8, 0.72, 0.3 * alpha)))

        // Eyes: size from the genes (long rays → bigger) and age (youngsters → bigger)
        let gn = c.genes[i]
        var range: Float = 0
        let rays = c.rayGenes + i * MAX_RAYS
        for k in 0 ..< MAX_RAYS where rays[k].enabled { range += rays[k].range }
        let meanRange = gn.rayCount > 0 ? range / Float(gn.rayCount) : 10
        let youth = gn.adultSize > gn.birthSize ? 1 - (r - gn.birthSize) / (gn.adultSize - gn.birthSize) : 0
        let eye = r * (0.17 + 0.0035 * meanRange) * (1 + 0.45 * youth)
        let blinking = Int(age + id * 37) % 260 < 5
        drawEyePair(r * 0.6, r * 0.4, eye, alpha, blinking)
        if gn.rayCount >= 6 { drawEyePair(r * 0.25, r * 0.55, eye * 0.6, alpha, blinking) }
    }

    private func drawEyePair(_ ex: Float, _ ey: Float, _ eye: Float, _ alpha: Float, _ closed: Bool) {
        let dark = SIMD4<Float>(15 / 255, 20 / 255, 25 / 255, alpha)
        for side: Float in [-1, 1] {
            if closed {
                add(.capsule(w(ex - eye, side * ey), w(ex + eye, side * ey), max(0.25, eye * 0.18), fill: dark))
            } else {
                add(.circle(w(ex, side * ey), eye, fill: SIMD4(245 / 255, 245 / 255, 235 / 255, alpha)))
                add(.circle(w(ex + eye * 0.35, side * ey), eye * 0.55, fill: dark))
            }
        }
    }

    /// Lineage pattern: hue drifts only a little between parent and child, so families share it.
    private func drawPattern(hue: Float, r: Float, alpha: Float) {
        let kind = Int(hue / 45) % 4
        guard kind != 0 else { return }
        let color = hsla(hue, 0.55, 0.3, 0.55 * alpha)
        let width = max(0.25, r * 0.08)
        switch kind {
        case 1: // cross stripes
            for x: Float in [-0.65, -0.25, 0.15] {
                add(.capsule(w(r * x, -r * 0.62), w(r * (x - 0.1), r * 0.62), width, fill: color))
            }
        case 2: // spots
            for (x, y): (Float, Float) in [(-0.6, -0.3), (-0.2, 0.35), (0.1, -0.35), (-0.75, 0.25)] {
                add(.circle(w(r * x, r * y), r * 0.13, fill: color))
            }
        default: // dorsal line
            add(.capsule(w(-r * 1.05, 0), w(r * 0.3, 0), width, fill: color))
        }
    }

    // MARK: - Limbs (a picture only; locomotion uses numbers derived from the genes)

    /// ONE kind of limb: two segments (hip → joint → tip). Thin & long looks like a leg, wide like a
    /// paddle (a membrane on the outer segment grows with the width). In water every limb strokes;
    /// on ground a limb that reaches the ground steps, one that doesn't just flops.
    private func drawLimbs(_ c: CreatureRefs, _ i: Int, alpha: Float, zoom: Float) {
        let n = Int(c.genes[i].limbCount)
        guard n > 0 else { return }
        let r = c.radius[i]
        let swimming = MEDIA[Int(c.biome[i])].density >= 0.5
        let hue = c.hue[i]
        let color = hsla(hue, 0.55, 0.42, 0.9 * alpha)
        let throttle = c.throttle[i]
        let gait = c.gait[i]
        let limbs = c.limbs + i * MAX_LIMBS

        for k in 0 ..< n {
            let limb = limbs[k]
            let sn = sin(limb.position), cs = cos(limb.position)
            let phase = (gait + (sn < 0 ? 0.5 : 0) + Float(k) * 0.25) * 2 * .pi
            if abs(sn) < 0.05 && cs < 0 {
                drawTail(r: r, limb: limb, phase: phase, swimming: swimming, throttle: throttle, hue: hue, alpha: alpha, zoom: zoom)
                continue
            }
            let hipX = cs * r * 0.8, hipY = sn * r * 0.8
            let l1 = limb.length * 0.55, l2 = limb.length * 0.45
            var jointX: Float, jointY: Float, tipX: Float, tipY: Float

            let reachesGround = abs(sn) > 0.2 && limb.length > r * 0.6
            if swimming || !reachesGround {
                // Stroke (water) or flop (can't stand on it): swing at the base, outer segment lags behind
                let amp: Float = swimming ? 0.2 + 0.4 * throttle : 0.12
                let a1 = limb.position + sin(phase) * amp
                let a2 = a1 + sin(phase - 0.9) * amp * 1.2
                jointX = hipX + cos(a1) * l1
                jointY = hipY + sin(a1) * l1
                tipX = jointX + cos(a2) * l2
                tipY = jointY + sin(a2) * l2
            } else {
                // Step: the foot moves along the body (planted → slides back), lifted on the way forward
                let side: Float = sn < 0 ? -1 : 1
                let along = cos(phase) * min(limb.length * 0.45, r * 1.2) * 0.5
                let lift = max(0, sin(phase))
                let reach = limb.length * (0.8 - 0.15 * lift)
                tipX = hipX + along
                tipY = hipY + side * reach
                jointX = hipX + along * 0.4
                jointY = hipY + side * (reach * 0.55 + limb.length * 0.12)
            }

            // Bone: thickness grows a little with width; thin limbs stay thin
            let bone = max(0.5, min(limb.width * 0.35, r * 0.4)) / 2
            let hip = w(hipX, hipY), joint = w(jointX, jointY), tip = w(tipX, tipY)
            add(.capsule(hip, joint, bone, fill: color))
            add(.capsule(joint, tip, bone, fill: color))

            // Membrane on the outer segment: invisible for thin legs, a full blade for wide paddles
            let half = min(limb.width, limb.length) * 0.5
            if half > 1 {
                let d = tip - joint
                let len = max(1e-3, simd_length(d))
                let mid = joint + d * 0.5
                add(.ellipse(mid, len * 0.55, half, angle: atan2(d.y, d.x), fill: hsla(hue, 0.55, 0.42, 0.7 * alpha)))
            }
        }
    }

    private static let tailSegments = 6

    /// Elegant segmented tail: one smooth tapering silhouette in the body colour, with a travelling
    /// wave and faint ridges between segments. Strong wave when swimming, a gentle sway on land.
    private func drawTail(r: Float, limb: Limb, phase: Float, swimming: Bool, throttle: Float, hue: Float, alpha: Float, zoom: Float) {
        let n = SceneBuilder.tailSegments
        let seg = limb.length / Float(n)
        let amp: Float = swimming ? 0.12 + 0.18 * throttle : 0.05
        let base = r * 0.55
        let tipR = max(0.4, r * 0.08)
        @inline(__always) func half(_ k: Int) -> Float { base + (tipR - base) * Float(k) / Float(n) }

        // Spine
        var xs = (Float(-r * 0.95), Float(0))
        var heading: Float = .pi
        var spine: [(SIMD2<Float>, Float)] = [(w(xs.0, xs.1), heading)]
        spine.reserveCapacity(n + 1)
        for k in 1 ... n {
            heading += sin(phase - Float(k) * 0.75) * amp * Float(k) / Float(n)
            xs = (xs.0 + cos(heading) * seg, xs.1 + sin(heading) * seg)
            spine.append((w(xs.0, xs.1), heading))
        }

        // Outline pass (slightly bigger, dark), then fill pass: a clean silhouette without seams
        let outline = max(0.5, r * 0.08)
        let dark = hsla(hue, 0.6, 0.24, alpha)
        for k in 0 ..< n { add(.capsule(spine[k].0, spine[k + 1].0, half(k) + outline, half(k + 1) + outline, fill: dark)) }
        let fill = hsla(hue, 0.62, 0.5, alpha)
        for k in 0 ..< n { add(.capsule(spine[k].0, spine[k + 1].0, half(k), half(k + 1), fill: fill)) }

        // Segment ridges
        if r * zoom >= 5 {
            let ridge = hsla(hue, 0.6, 0.28, 0.45 * alpha)
            for k in 1 ..< n {
                let hw = half(k) * 0.85
                // Across the spine (in body space), then to world
                let h = spine[k].1
                let across = axisX * (-sin(h) * hw) + axisY * (cos(h) * hw)
                add(.capsule(spine[k].0 - across, spine[k].0 + across, max(0.2, r * 0.025), fill: ridge))
            }
        }
    }
}
