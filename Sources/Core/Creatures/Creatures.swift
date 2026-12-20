/// All creatures, stored column-wise (structure of arrays): every field is one contiguous buffer,
/// indexed by the creature's slot. Hot loops read only the columns they need, and parallel phases
/// write disjoint slots without locks. Slots are dense: removal swaps the last creature in.
/// A creature's identity across ticks is `uid`, not its slot.
public final class Creatures {
    public private(set) var count = 0
    private var nextUid: Int64 = 1

    // Kinematics (arcade body: no rotation physics; facing is a separate angle)
    public let posX = Column<Float>(fill: 0)
    public let posY = Column<Float>(fill: 0)
    public let velX = Column<Float>(fill: 0)
    public let velY = Column<Float>(fill: 0)
    /// Facing (radians). Changed only by turning (brain + lopsided limbs), NOT by the velocity —
    /// so a body can slide sideways (one fin in water, river current, a bump).
    public let angle = Column<Float>(fill: 0)
    public let radius = Column<Float>(fill: 1)
    public let mass = Column<Float>(fill: 1)
    /// Current biome's top speed / steering force (picked every tick from `motion`).
    public let maxSpeed = Column<Float>(fill: 0)
    public let maxForce = Column<Float>(fill: 0)

    // Life
    public let energy = Column<Float>(fill: 0)
    public let maxEnergy = Column<Float>(fill: 1)
    public let upkeep = Column<Float>(fill: 0)
    public let age = Column<Float>(fill: 0)
    public let alive = Column<Bool>(fill: false)
    public let generation = Column<Int32>(fill: 0)
    public let offspring = Column<Int32>(fill: 0)
    /// Pellets eaten in this life.
    public let eaten = Column<Int32>(fill: 0)
    public let uid = Column<Int64>(fill: 0)
    /// Colour hue (0…360), inherited with small drift so lineages are visible.
    public let hue = Column<Float>(fill: 0)
    /// Biome under the creature (updated every tick).
    public let biome = Column<UInt8>(fill: 0)

    // Brain state
    /// Last throttle (0..1) — drives movement cost and the limb animation.
    public let throttle = Column<Float>(fill: 0)
    /// Last turn decision (-1..1), kept between thoughts.
    public let turn = Column<Float>(fill: 0)
    /// Last brain decision (output > 0.5).
    public let wantsToReproduce = Column<Bool>(fill: false)
    /// Ticks until the next thought; random start staggers creatures.
    public let thinkIn = Column<Int32>(fill: 0)
    /// Limb animation phase in cycles (visual only).
    public let gait = Column<Float>(fill: 0)

    // Genome-derived (fixed for life) and size-derived (updated as it grows)
    public let genes = Column<Genes>(fill: .zero)
    /// Limbs relative to body size (decoded genes).
    public let limbGenes = Column<Limb>(stride: MAX_LIMBS, fill: .zero)
    /// Limbs in world units (current size).
    public let limbs = Column<Limb>(stride: MAX_LIMBS, fill: .zero)
    /// What the body can do in each biome, indexed by biome id.
    public let motion = Column<Motion>(stride: Biome.count, fill: .zero)
    public let rayGenes = Column<RayGene>(stride: MAX_RAYS, fill: .off)
    /// Current ray lengths (0 = empty slot).
    public let rayLength = Column<Float>(stride: MAX_RAYS, fill: 0)
    /// Last hit distance per slot (for drawing); ray length = no hit.
    public let rayHit = Column<Float>(stride: MAX_RAYS, fill: 0)

    /// Brain memory cells (outputs fed back as inputs); zero at birth, not inherited.
    public let memory = Column<Float>(stride: Brain.memory, fill: 0)

    // Heritable
    public let brain = Column<Float>(stride: Brain.paramCount, fill: 0)
    public let genome = Column<Float>(stride: CREATURE_GENOME.count, fill: 0)

    private lazy var columns: [AnyColumn] = [
        posX, posY, velX, velY, angle, radius, mass, maxSpeed, maxForce,
        energy, maxEnergy, upkeep, age, alive, generation, offspring, eaten, uid, hue, biome,
        throttle, turn, wantsToReproduce, thinkIn, gait,
        genes, limbGenes, limbs, motion, rayGenes, rayLength, rayHit, memory, brain, genome,
    ]

    public init() {}

    /// Appends an empty slot (caller fills brain + genome, then calls `born`). Returns its index.
    func allocate() -> Int {
        let i = count
        if i + 1 > posX.capacity { for c in columns { c.reserve(i + 1) } }
        count += 1
        return i
    }

    /// Swap-remove: the last creature takes slot `i`.
    func remove(_ i: Int) {
        let last = count - 1
        if i != last { for c in columns { c.copyRow(from: last, to: i) } }
        count -= 1
    }

    /// Decodes the genome in slot `i` and sets up a newborn at genes.birthSize with
    /// ENERGY.birthStore of a full store.
    func born(_ i: Int, x: Float, y: Float, generation gen: Int32, hue h: Float, angle a: Float, thinkIn t: Int32, gait g: Float) {
        let gn = decodeGenes(genome.row(i), limbs: limbGenes.row(i), rays: rayGenes.row(i))
        genes[i] = gn
        posX[i] = x
        posY[i] = y
        velX[i] = 0
        velY[i] = 0
        angle[i] = a
        age[i] = 0
        alive[i] = true
        generation[i] = gen
        offspring[i] = 0
        eaten[i] = 0
        uid[i] = nextUid
        nextUid += 1
        hue[i] = h
        throttle[i] = 0
        turn[i] = 0
        wantsToReproduce[i] = false
        thinkIn[i] = t
        gait[i] = g
        setSize(i, gn.birthSize)
        energy[i] = ENERGY.birthStore * maxEnergy[i]
        rayHit.fillRow(i, with: 0)
        memory.fillRow(i, with: 0)
    }

    /// Resize body, eyes, store and motion (clamped to the genetic range).
    func setSize(_ i: Int, _ r: Float) {
        refs().setSize(i, r)
    }

    /// Raw pointers to the columns, for hot loops. Taking them once per chunk avoids a retain/release
    /// per field access — which, with all cores touching the same column objects, would make the
    /// parallel phase SLOWER than a serial one (atomic refcount contention).
    /// Valid until the store grows (only serial phases add creatures).
    public func refs() -> CreatureRefs { CreatureRefs(self) }

    /// Lived long and had children = good. Used for the hall of fame.
    @inline(__always) public func fitness(_ i: Int) -> Float {
        age[i] + Float(offspring[i]) * 300
    }

    /// Slot of the creature with this uid, or nil (linear; UI use only).
    public func slot(of id: Int64) -> Int? {
        for i in 0 ..< count where uid[i] == id { return i }
        return nil
    }
}

/// Unretained view of the creature columns (see `Creatures.refs()`).
public struct CreatureRefs {
    public let posX, posY, velX, velY, angle, radius, mass, maxSpeed, maxForce: UnsafeMutablePointer<Float>
    public let energy, maxEnergy, upkeep, age, throttle, turn, gait, hue: UnsafeMutablePointer<Float>
    public let alive, wantsToReproduce: UnsafeMutablePointer<Bool>
    public let biome: UnsafeMutablePointer<UInt8>
    public let thinkIn: UnsafeMutablePointer<Int32>
    public let uid: UnsafeMutablePointer<Int64>
    public let genes: UnsafeMutablePointer<Genes>
    public let limbGenes, limbs: UnsafeMutablePointer<Limb>
    public let motion: UnsafeMutablePointer<Motion>
    public let rayGenes: UnsafeMutablePointer<RayGene>
    public let rayLength, rayHit, brain, memory: UnsafeMutablePointer<Float>

    init(_ c: Creatures) {
        posX = c.posX.base; posY = c.posY.base; velX = c.velX.base; velY = c.velY.base
        angle = c.angle.base; radius = c.radius.base; mass = c.mass.base
        maxSpeed = c.maxSpeed.base; maxForce = c.maxForce.base
        energy = c.energy.base; maxEnergy = c.maxEnergy.base; upkeep = c.upkeep.base; age = c.age.base
        throttle = c.throttle.base; turn = c.turn.base; gait = c.gait.base; hue = c.hue.base; uid = c.uid.base
        alive = c.alive.base; wantsToReproduce = c.wantsToReproduce.base
        biome = c.biome.base; thinkIn = c.thinkIn.base; genes = c.genes.base
        limbGenes = c.limbGenes.base; limbs = c.limbs.base; motion = c.motion.base
        rayGenes = c.rayGenes.base; rayLength = c.rayLength.base; rayHit = c.rayHit.base; brain = c.brain.base
        memory = c.memory.base
    }

    /// Resize body, eyes, store and motion (clamped to the genetic range).
    @inline(__always)
    func setSize(_ i: Int, _ r: Float) {
        let gn = genes[i]
        let r = min(max(r, gn.birthSize), gn.adultSize)
        let s = bodyStats(gn, radius: r,
                          limbGenes: limbGenes + i * MAX_LIMBS, rayGenes: rayGenes + i * MAX_RAYS,
                          limbs: limbs + i * MAX_LIMBS, motion: motion + i * Biome.count, rayLength: rayLength + i * MAX_RAYS)
        radius[i] = r
        mass[i] = s.mass
        maxEnergy[i] = s.maxEnergy
        upkeep[i] = s.upkeep
        if energy[i] > s.maxEnergy { energy[i] = s.maxEnergy }
    }
}
