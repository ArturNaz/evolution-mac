import Foundation

/// Ray slots. Brain input size depends on this — changing it invalidates saved brains.
public let MAX_RAYS = 8
/// Radius range for newborns and adults.
public let BIRTH_SIZE: (min: Float, max: Float) = (2, 6)
public let ADULT_SIZE: (min: Float, max: Float) = (4, 12)
public let LITTER: (min: Float, max: Float) = (1, 8)
/// Body plan of the limbs, like real bilateral animals: genes describe PAIRS, and the left limb
/// mirrors the right one (one mutation changes both sides). A small asymmetry gene can still make
/// one side longer. Plus one AXIAL limb on the body's axis (a tail at the rear, or a front
/// appendage), which never unbalances the body. Limbs are only numbers here (and a picture in the
/// renderer) — see Locomotion.swift.
public let LIMB_PAIRS = 2
public let MAX_LIMBS = LIMB_PAIRS * 2 + 1

private func pairGenes(_ i: Int, enabled: Bool) -> [GeneSpec] {
    [
        .bool("pair\(i).enabled", enabled),
        // Attachment angle on the right side: 0 front … π/2 side … π rear; the left one mirrors it.
        .float("pair\(i).position", 0.15, .pi - 0.15, .pi / 2),
        // Length relative to body radius.
        .float("pair\(i).length", 0.3, 3, 1.5),
        // Blade / foot width relative to length (wide = paddle / snowshoe).
        .float("pair\(i).width", 0.05, 1, 0.2),
        // Strokes per tick at full throttle.
        .float("pair\(i).tempo", 0.02, 0.6, 0.15),
        // Right limb ×(1 + asym), left ×(1 − asym) in length. 0 = perfectly symmetric.
        .float("pair\(i).asym", -0.4, 0.4, 0),
    ]
}

/// The creature's DNA. Same genes, ranges and order as the browser version.
/// To add a trait: add a gene here, read it in decodeGenes(), and (if it should have a price)
/// charge for it in bodyStats().
public let CREATURE_GENOME: GenomeSchema = {
    var specs: [GeneSpec] = [
        .float("birthSize", BIRTH_SIZE.min, BIRTH_SIZE.max, 3),
        .float("adultSize", ADULT_SIZE.min, ADULT_SIZE.max, 7),
        // Can reproduce from this fraction of adultSize.
        .float("maturity", 0.5, 1, 0.8),
        // How fast spare energy is turned into body (0 = never grows).
        .float("growthRate", 0, 1, 0.5),
        // Muscle strength: more force for every limb, costs upkeep.
        .float("muscle", 0.2, 1.5, 0.8),
        // Children per birth: random in [litterMin, litterMax], like real animals.
        .int("litterMin", LITTER.min, LITTER.max, 1),
        .int("litterMax", LITTER.min, LITTER.max, 2),
        // Ticks until aging kicks in. Longer life costs more upkeep.
        .float("lifespan", 2000, 30000, 8000),
    ]
    for i in 0 ..< MAX_RAYS {
        specs.append(.bool("ray\(i).enabled"))
        specs.append(.float("ray\(i).angle", -.pi, .pi, 0))
        // Ray length = radius × range: eyes grow with the body.
        specs.append(.float("ray\(i).range", 3, 40, 20))
    }
    specs += pairGenes(0, enabled: true)
    specs += pairGenes(1, enabled: false)
    specs += [
        .bool("axial.enabled", false),
        // true = tail at the rear, false = appendage at the front.
        .bool("axial.rear", true),
        .float("axial.length", 0.3, 3, 1.5),
        .float("axial.width", 0.05, 1, 0.5),
        .float("axial.tempo", 0.02, 0.6, 0.3),
    ]
    return GenomeSchema(specs)
}()

/// Gene indices resolved once (no string lookups per birth).
enum G {
    static let s = CREATURE_GENOME
    static let birthSize = s.indexOf("birthSize")
    static let adultSize = s.indexOf("adultSize")
    static let maturity = s.indexOf("maturity")
    static let growthRate = s.indexOf("growthRate")
    static let muscle = s.indexOf("muscle")
    static let litterMin = s.indexOf("litterMin")
    static let litterMax = s.indexOf("litterMax")
    static let lifespan = s.indexOf("lifespan")
    static let rayEnabled = (0 ..< MAX_RAYS).map { s.indexOf("ray\($0).enabled") }
    static let rayAngle = (0 ..< MAX_RAYS).map { s.indexOf("ray\($0).angle") }
    static let rayRange = (0 ..< MAX_RAYS).map { s.indexOf("ray\($0).range") }
    static let pairEnabled = (0 ..< LIMB_PAIRS).map { s.indexOf("pair\($0).enabled") }
    static let pairPosition = (0 ..< LIMB_PAIRS).map { s.indexOf("pair\($0).position") }
    static let pairLength = (0 ..< LIMB_PAIRS).map { s.indexOf("pair\($0).length") }
    static let pairWidth = (0 ..< LIMB_PAIRS).map { s.indexOf("pair\($0).width") }
    static let pairTempo = (0 ..< LIMB_PAIRS).map { s.indexOf("pair\($0).tempo") }
    static let pairAsym = (0 ..< LIMB_PAIRS).map { s.indexOf("pair\($0).asym") }
    static let axialEnabled = s.indexOf("axial.enabled")
    static let axialRear = s.indexOf("axial.rear")
    static let axialLength = s.indexOf("axial.length")
    static let axialWidth = s.indexOf("axial.width")
    static let axialTempo = s.indexOf("axial.tempo")
    /// Body-plan genes (limbs, tail, eyes): fully random in brand-new creatures.
    static let isBodyPlan: [Bool] = s.specs.map {
        $0.name.hasPrefix("pair") || $0.name.hasPrefix("axial.") || $0.name.hasPrefix("ray")
    }
}

/// Constants of the world's energy economy.
public enum ENERGY {
    /// Energy locked in one unit of body mass: price of growing it or of a child's body.
    public static let perMass: Float = 100
    /// Max stored energy per unit of mass.
    public static let storePerMass: Float = 200
    /// A newborn starts with this fraction of its max store (paid by the parent).
    public static let birthStore: Float = 0.5
    /// Max mass gained per tick at growthRate = 1.
    public static let growthPerTick: Float = 0.002
    /// Only grow while the store is above this fraction of max (don't starve to grow).
    public static let growthMinStore: Float = 0.3
}

/// Energy prices. Costs are DERIVED from traits, never genes themselves —
/// otherwise evolution would simply set its own costs to zero.
public enum COSTS {
    /// Per tick, × metabolicMass: just being alive.
    public static let base: Float = 0.04
    /// Extra base upkeep per 10 000 ticks of lifespan (long life isn't free).
    public static let longevity: Float = 0.15
    /// Per tick, per enabled ray.
    public static let ray: Float = 0.004
    /// Per tick, per pixel of current ray length.
    public static let rayLength: Float = 0.00005
    /// Per tick, × muscle × metabolicMass: keeping muscles.
    public static let muscle: Float = 0.02
    /// Turning is done by the same limbs as moving, so it costs like moving: the body's locomotion
    /// power in this medium × turn² × this share (1 = a full-speed spin costs as much as full throttle).
    /// Small corrections are almost free; spinning in place is not.
    public static let turn: Float = 1
    /// Kleiber's law: metabolism grows as mass^0.75, not linearly, so per unit of body a big
    /// creature is cheaper to run. 1 = linear (size has no economy of scale).
    public static let scaling: Float = 0.75
}

/// Limb tissue is lighter than the body (thin).
private let LIMB_DENSITY: Float = 0.5
/// Body area (px²) of one unit of mass: a radius-6 circle.
private let BODY_AREA_PER_MASS: Float = .pi * 36

/// Mass of a body with this radius (radius 6 = mass 1).
@inline(__always) public func massOf(_ radius: Float) -> Float {
    (radius / 6) * (radius / 6)
}

/// One eye slot as encoded by the genes.
public struct RayGene: BitwiseCopyable, Sendable {
    /// Relative to the facing direction (radians).
    public var angle: Float
    /// Ray length = radius × range.
    public var range: Float
    public var enabled: Bool

    public static let off = RayGene(angle: 0, range: 0, enabled: false)
}

/// Scalar genes, fixed for life — decoded once at birth.
/// Limbs (relative to body size) and rays live in strided columns next to it.
public struct Genes: BitwiseCopyable, Sendable {
    public var birthSize: Float
    public var adultSize: Float
    /// Radius at which reproduction becomes possible.
    public var matureSize: Float
    public var growthRate: Float
    public var muscle: Float
    public var litterMin: Int32
    public var litterMax: Int32
    public var lifespan: Float
    /// Energy a parent pays per child: the child's body + its starting store.
    public var childCost: Float
    public var limbCount: Int32
    public var rayCount: Int32

    public static let zero = Genes(birthSize: 0, adultSize: 0, matureSize: 0, growthRate: 0, muscle: 0,
                                   litterMin: 0, litterMax: 0, lifespan: 1, childCost: 0, limbCount: 0, rayCount: 0)
}

/// Decodes a genome row. Writes limbs relative to body size (pairs already mirrored) into
/// `limbs[0..<MAX_LIMBS]` and eye slots into `rays[0..<MAX_RAYS]`.
public func decodeGenes(_ g: UnsafePointer<Float>, limbs: UnsafeMutablePointer<Limb>, rays: UnsafeMutablePointer<RayGene>) -> Genes {
    let s = CREATURE_GENOME
    let birthSize = s.number(g, G.birthSize)
    // Genes mutate independently, so keep them consistent here
    let adultSize = max(birthSize, s.number(g, G.adultSize))
    let a = s.number(g, G.litterMin)
    let b = s.number(g, G.litterMax)

    var rayCount: Int32 = 0
    for i in 0 ..< MAX_RAYS {
        if s.flag(g, G.rayEnabled[i]) {
            rays[i] = RayGene(angle: s.number(g, G.rayAngle[i]), range: s.number(g, G.rayRange[i]), enabled: true)
            rayCount += 1
        } else {
            rays[i] = .off
        }
    }

    var limbCount = 0
    for i in 0 ..< LIMB_PAIRS where s.flag(g, G.pairEnabled[i]) {
        let position = s.number(g, G.pairPosition[i])
        let length = s.number(g, G.pairLength[i])
        let width = s.number(g, G.pairWidth[i])
        let tempo = s.number(g, G.pairTempo[i])
        let asym = s.number(g, G.pairAsym[i])
        // Right side (+angle on a y-down screen) and its mirror on the left
        limbs[limbCount] = Limb(position: position, length: length * (1 + asym), width: width, tempo: tempo)
        limbs[limbCount + 1] = Limb(position: -position, length: length * (1 - asym), width: width, tempo: tempo)
        limbCount += 2
    }
    if s.flag(g, G.axialEnabled) {
        limbs[limbCount] = Limb(
            position: s.flag(g, G.axialRear) ? .pi : 0,
            length: s.number(g, G.axialLength),
            width: s.number(g, G.axialWidth),
            tempo: s.number(g, G.axialTempo)
        )
        limbCount += 1
    }
    for k in limbCount ..< MAX_LIMBS { limbs[k] = .zero }

    let childMass = massOf(birthSize)
    let childCost = childMass * (ENERGY.perMass + ENERGY.birthStore * ENERGY.storePerMass)
    // Physical limit: no more children than a full-grown body can carry.
    // Without it most random genomes are sterile (store < cost of their max litter).
    let adultStore = ENERGY.storePerMass * massOf(adultSize)
    let carryable = max(1, ((adultStore * 0.95) / childCost).rounded(.down))
    let litterMax = min(max(a, b), carryable)

    return Genes(
        birthSize: birthSize,
        adultSize: adultSize,
        matureSize: birthSize + (adultSize - birthSize) * s.number(g, G.maturity),
        growthRate: s.number(g, G.growthRate),
        muscle: s.number(g, G.muscle),
        litterMin: Int32(min(a, b, litterMax)),
        litterMax: Int32(litterMax),
        lifespan: s.number(g, G.lifespan),
        childCost: childCost,
        limbCount: Int32(limbCount),
        rayCount: rayCount
    )
}

/// Everything that depends on the CURRENT size (scalars; limbs/motion/rays go to columns).
public struct BodyScalars {
    public var mass: Float
    public var maxEnergy: Float
    /// Energy per tick regardless of movement (before aging).
    public var upkeep: Float
}

/// Recomputes size-dependent stats: limbs in world units, per-biome motion, ray lengths.
public func bodyStats(
    _ genes: Genes, radius: Float,
    limbGenes: UnsafePointer<Limb>, rayGenes: UnsafePointer<RayGene>,
    limbs: UnsafeMutablePointer<Limb>, motion: UnsafeMutablePointer<Motion>, rayLength: UnsafeMutablePointer<Float>
) -> BodyScalars {
    // Limbs scale with the body; their mass adds to the body's (big paddles aren't free)
    let n = Int(genes.limbCount)
    var limbArea: Float = 0
    for k in 0 ..< n {
        let g = limbGenes[k]
        let length = g.length * radius
        let width = g.width * length
        limbs[k] = Limb(position: g.position, length: length, width: width, tempo: g.tempo)
        limbArea += length * width
    }
    let bodyMass = massOf(radius)
    let mass = bodyMass + (limbArea * LIMB_DENSITY) / BODY_AREA_PER_MASS

    var totalRay: Float = 0
    for i in 0 ..< MAX_RAYS {
        let g = rayGenes[i]
        let l = g.enabled ? radius * g.range : 0
        rayLength[i] = l
        totalRay += l
    }

    // Metabolic mass (Kleiber): equals mass at mass 1 (radius 6)
    let metabolicMass = pow(mass, COSTS.scaling)
    let upkeep = COSTS.base * metabolicMass * (1 + COSTS.longevity * genes.lifespan / 10_000)
        + COSTS.muscle * genes.muscle * metabolicMass
        + COSTS.ray * Float(genes.rayCount)
        + COSTS.rayLength * totalRay
    for b in 0 ..< Biome.count {
        motion[b] = computeMotion(limbs, n, muscle: genes.muscle, radius: radius, mass: mass, medium: MEDIA[b])
    }
    return BodyScalars(mass: mass, maxEnergy: ENERGY.storePerMass * bodyMass, upkeep: upkeep)
}

/// Upkeep multiplier from age: ~1 while young, ×2 at lifespan, ×17 at twice the lifespan.
@inline(__always) public func agingFactor(_ age: Float, _ lifespan: Float) -> Float {
    let x = age / lifespan
    let x2 = x * x
    return 1 + x2 * x2
}

/// Brand-new genome. The BODY PLAN (which limbs/tail/eyes exist, their shape and placement) is fully
/// random — no templates, so ways of life like swimming are found by evolution itself. Life-history
/// genes (sizes, litter, maturity, growth, lifespan, muscle) start from viable defaults + noise:
/// fully random ones are mostly non-viable and just waste the seed.
public func freshGenome(_ g: UnsafeMutablePointer<Float>, _ random: Random) {
    let s = CREATURE_GENOME
    s.defaults(g, random)
    s.mutate(g, MutationOptions(rate: 1, strength: 0.15, flipRate: 0), random)
    for i in 0 ..< s.count where G.isBodyPlan[i] {
        g[i] = s.specs[i].kind == .bool ? (random.float() < 0.5 ? 1 : 0) : random.float()
    }
}
