import Foundation
/// Population averages — shows where evolution is heading.
public struct TraitStats: Sendable {
    public var rays: Float = 0
    /// Average over existing rays, not creatures.
    public var rayLength: Float = 0
    public var size: Float = 0
    public var birthSize: Float = 0
    public var adultSize: Float = 0
    public var litter: Float = 0
    public var lifespan: Float = 0
    public var growthRate: Float = 0
    public var limbs: Float = 0
    public var muscle: Float = 0
    /// Share of creatures with a tail (axial limb at the rear).
    public var tail: Float = 0
    /// Average top speed on land (meadow) and in deep water — shows where the population lives.
    public var landSpeed: Float = 0
    public var waterSpeed: Float = 0

    public init() {}
}

extension Simulation {
    /// How many creatures are in each biome right now (index = biome id).
    public func biomeCounts() -> [Int] {
        var counts = [Int](repeating: 0, count: Biome.count)
        let c = creatures.refs()
        for i in 0 ..< creatures.count { counts[Int(c.biome[i])] += 1 }
        return counts
    }

    public func traitStats() -> TraitStats {
        var s = TraitStats()
        let c = creatures.refs()
        let n = creatures.count
        guard n > 0 else { return s }
        var rayTotal: Float = 0, rayN: Float = 0
        for i in 0 ..< n {
            let g = c.genes[i]
            s.rays += Float(g.rayCount)
            for k in 0 ..< MAX_RAYS {
                let l = c.rayLength[i * MAX_RAYS + k]
                if l > 0 { rayTotal += l; rayN += 1 }
            }
            s.size += c.radius[i]
            s.birthSize += g.birthSize
            s.adultSize += g.adultSize
            s.litter += Float(g.litterMin + g.litterMax) / 2
            s.lifespan += g.lifespan
            s.growthRate += g.growthRate
            s.limbs += Float(g.limbCount)
            s.muscle += g.muscle
            let limbs = c.limbGenes + i * MAX_LIMBS
            for k in 0 ..< Int(g.limbCount) where abs(sin(limbs[k].position)) < 0.05 && cos(limbs[k].position) < 0 {
                s.tail += 1
                break
            }
            s.landSpeed += c.motion[i * Biome.count + Int(Biome.meadow)].maxSpeed
            s.waterSpeed += c.motion[i * Biome.count + Int(Biome.deep)].maxSpeed
        }
        let d = Float(n)
        s.rays /= d; s.size /= d; s.birthSize /= d; s.adultSize /= d; s.litter /= d; s.lifespan /= d
        s.growthRate /= d; s.limbs /= d; s.muscle /= d; s.tail /= d; s.landSpeed /= d; s.waterSpeed /= d
        s.rayLength = rayN > 0 ? rayTotal / rayN : 0
        return s
    }
}
