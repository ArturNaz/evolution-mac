import Foundation

/// Global knobs that trade accuracy for speed (UI can change them live).
public struct SimTuning: Sendable, Codable {
    /// Brain + eyes run once every N ticks ("reaction time"); in between the creature keeps its last
    /// decision. Creatures are staggered, so the load is even. 1 = every tick (most precise).
    public var thinkEvery: Int32 = 2

    public init() {}
}

/// Per-creature behaviour for one tick: sense → think → act → metabolize → move.
/// Body from the genome, behaviour from the brain:
/// - grows from genes.birthSize to genes.adultSize, paying ENERGY.perMass per unit of mass
/// - the brain decides WHEN to reproduce; genes decide how many children and how big
/// - movement: limbs (genes) → per-biome Motion numbers → steering force → arcade body.
///   The biome under the creature picks which numbers apply; rivers carry it along.
///
/// `update(range)` touches ONLY the creatures in `range` and only reads shared state (map, grids),
/// so disjoint ranges run in parallel without locks.
final class CreatureSystem {
    private unowned(unsafe) let c: Creatures
    private unowned(unsafe) let physics: Physics
    private unowned(unsafe) let map: BiomeMap
    var tuning = SimTuning()

    init(creatures: Creatures, physics: Physics, map: BiomeMap) {
        c = creatures
        self.physics = physics
        self.map = map
    }

    func update(_ range: Range<Int>) {
        // Raw views taken once per chunk: no refcounting inside the loop (see Creatures.refs())
        let ctx = Context(c: c.refs(), map: MapView(map), rays: physics.rayCaster(), media: MEDIA, thinkEvery: tuning.thinkEvery)
        withUnsafeTemporaryAllocation(of: Float.self, capacity: Brain.inputs + Brain.outputs) { scratch in
            let input = scratch.baseAddress!
            let output = input + Brain.inputs
            for i in range { ctx.step(i, input, output) }
        }
    }

    /// Everything one creature step needs, as plain values and pointers.
    private struct Context {
        let c: CreatureRefs
        let map: MapView
        let rays: RayCaster
        let media: UnsafeMutablePointer<Medium>
        let thinkEvery: Int32

        @inline(__always)
        func step(_ i: Int, _ input: UnsafeMutablePointer<Float>, _ output: UnsafeMutablePointer<Float>) {
            guard c.alive[i] else { return }

            // Movement numbers of the biome under the creature
            let cell = map.cellIndex(c.posX[i], c.posY[i])
            let b = map.biome[cell]
            c.biome[i] = b
            let m = c.motion[i * Biome.count + Int(b)]
            c.maxSpeed[i] = m.maxSpeed
            c.maxForce[i] = m.maxForce

            c.thinkIn[i] -= 1
            if c.thinkIn[i] < 0 {
                think(i, input, output)
                c.thinkIn[i] = thinkEvery - 1
            }

            // Act on the latest decision every tick: turn (brain within turnRate + yaw from lopsided
            // limbs), then push along the facing plus any sideways slide (one-sided fins in water)
            let t = c.throttle[i]
            var a = c.angle[i] + c.turn[i] * m.turnRate + m.yawBias * t
            if a > .pi { a -= 2 * .pi } else if a < -.pi { a += 2 * .pi } // keep Float precision
            c.angle[i] = a
            let fx = cos(a), fy = sin(a)
            let forward = t * m.maxSpeed
            let side = t * m.sideDrift
            // Steering: desired velocity − current, limited by maxForce → acceleration = F / mass
            var vx = c.velX[i], vy = c.velY[i]
            var sx = fx * forward - fy * side - vx
            var sy = fy * forward + fx * side - vy
            let mag2 = sx * sx + sy * sy
            if mag2 > m.maxForce * m.maxForce {
                let k = m.maxForce / mag2.squareRoot()
                sx *= k
                sy *= k
            }
            let invMass = 1 / c.mass[i]
            vx += sx * invMass
            vy += sy * invMass
            let speed2 = vx * vx + vy * vy
            if speed2 > m.maxSpeed * m.maxSpeed {
                let k = m.maxSpeed / speed2.squareRoot()
                vx *= k
                vy *= k
            }
            c.velX[i] = vx
            c.velY[i] = vy
            // Integrate + rivers carry everything along (strong swimmers have to fight it)
            c.posX[i] += vx + map.flowX[cell] * ECOLOGY.driftSpeed
            c.posY[i] += vy + map.flowY[cell] * ECOLOGY.driftSpeed

            let gn = c.genes[i]
            let turn = c.turn[i]
            c.energy[i] -= c.upkeep[i] * agingFactor(c.age[i], gn.lifespan) + m.power * (t * t + COSTS.turn * turn * turn)
            advanceGait(i, t, b, (speed2 > m.maxSpeed * m.maxSpeed ? m.maxSpeed * m.maxSpeed : speed2).squareRoot())
            grow(i, gn)
            c.age[i] += 1
            if c.energy[i] <= 0 { c.alive[i] = false }
        }

        /// Visual only. On ground the legs step with the distance actually covered (one cycle per
        /// stride, so feet don't slide); in water fins beat with the throttle. Capped at 1/8 cycle per tick.
        @inline(__always)
        private func advanceGait(_ i: Int, _ throttle: Float, _ b: UInt8, _ speed: Float) {
            let n = Int(c.genes[i].limbCount)
            guard n > 0 else { return }
            let medium = media[Int(b)]
            let limbs = c.limbs + i * MAX_LIMBS
            var step: Float
            if medium.grip > 0 && medium.density < 0.5 {
                var length: Float = 0
                for k in 0 ..< n { length += limbs[k].length }
                step = speed / (2.4 * (length / Float(n)))
            } else {
                var tempo: Float = 0
                for k in 0 ..< n { tempo += limbs[k].tempo }
                step = (tempo / Float(n)) * throttle * 0.5
            }
            c.gait[i] += min(step, 0.125)
        }

        /// Turns spare energy into body mass at ENERGY.perMass.
        @inline(__always)
        private func grow(_ i: Int, _ gn: Genes) {
            guard c.radius[i] < gn.adultSize, gn.growthRate > 0 else { return }
            guard c.energy[i] >= ENERGY.growthMinStore * c.maxEnergy[i] else { return }
            let mass = c.mass[i]
            let gain = min(ENERGY.growthPerTick * gn.growthRate, massOf(gn.adultSize) - mass)
            guard gain > 0 else { return }
            c.energy[i] -= gain * ENERGY.perMass
            c.setSize(i, 6 * (mass + gain).squareRoot()) // inverse of massOf
        }

        /// Eyes + brain → new decision (turn, throttle, reproduce).
        @inline(__always)
        private func think(_ i: Int, _ input: UnsafeMutablePointer<Float>, _ output: UnsafeMutablePointer<Float>) {
            sense(i, input)
            Brain.predict(c.brain + i * Brain.paramCount, input: input, output: output)
            c.turn[i] = output[0] * 2 - 1
            c.throttle[i] = output[1]
            c.wantsToReproduce[i] = output[2] > 0.5
            (c.memory + i * Brain.memory).update(from: output + Brain.actions, count: Brain.memory)
        }

        /// Neural-network inputs, all in [0, 1]:
        /// [ eyes: MAX_RAYS × (food, obstacle, creature) | speed | energy | maturity | can afford litter
        ///   | age | medium density | ground grip | 1 | memory cells (last thought's memory outputs) ]
        /// Density/grip are what the body FEELS (water around it, ground under it) — not a biome label.
        /// Each ray: the channel of whatever is hit first gets its closeness (1 = touching, 0 = max range).
        @inline(__always)
        private func sense(_ i: Int, _ input: UnsafeMutablePointer<Float>) {
            let ch = Brain.sightChannels
            input.update(repeating: 0, count: MAX_RAYS * ch)
            let ox = c.posX[i], oy = c.posY[i], facing = c.angle[i]
            let genes = c.rayGenes + i * MAX_RAYS, lengths = c.rayLength + i * MAX_RAYS, hits = c.rayHit + i * MAX_RAYS
            for r in 0 ..< MAX_RAYS {
                let length = lengths[r]
                guard length > 0 else { continue }
                let a = facing + genes[r].angle
                let hit = rays.cast(ox, oy, cos(a), sin(a), length, ignore: Int32(i))
                hits[r] = hit.distance
                guard hit.kind != Physics.none else { continue }
                let channel = hit.kind == ItemKind.food ? 0 : hit.kind == ItemKind.creature ? 2 : 1
                input[r * ch + channel] = 1 - hit.distance / length
            }

            let gn = c.genes[i]
            let medium = media[Int(c.biome[i])]
            var k = MAX_RAYS * ch
            let vx = c.velX[i], vy = c.velY[i]
            input[k] = unit((vx * vx + vy * vy).squareRoot(), 3); k += 1
            input[k] = unit(c.energy[i], c.maxEnergy[i]); k += 1
            input[k] = gn.matureSize > gn.birthSize ? unit(c.radius[i] - gn.birthSize, gn.matureSize - gn.birthSize) : 1; k += 1
            input[k] = unit(c.energy[i], Float(gn.litterMax) * gn.childCost); k += 1
            input[k] = unit(c.age[i], gn.lifespan * 2); k += 1
            input[k] = medium.density; k += 1
            input[k] = unit(medium.grip, 1.2); k += 1
            input[k] = 1; k += 1 // constant input
            input.advanced(by: k).update(from: c.memory + i * Brain.memory, count: Brain.memory)
        }
    }

    /// Children to have right now. Brain said "yes" + adult + enough energy for the LARGEST possible
    /// litter → random count in the genetic range. (Serial: draws random numbers.)
    func litterSize(_ i: Int, _ c: CreatureRefs, _ random: Random) -> Int {
        let gn = c.genes[i]
        guard c.alive[i], c.wantsToReproduce[i] else { return 0 }
        guard c.radius[i] >= gn.matureSize else { return 0 }
        guard c.energy[i] > Float(gn.litterMax) * gn.childCost else { return 0 }
        return random.int(Int(gn.litterMin), Int(gn.litterMax))
    }
}

/// value / max, clamped to [0, 1].
@inline(__always) func unit(_ value: Float, _ max: Float) -> Float {
    guard max != 0 else { return 0 }
    let v = value / max
    return v < 0 ? 0 : v > 1 ? 1 : v
}
