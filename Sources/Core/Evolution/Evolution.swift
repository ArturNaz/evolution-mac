public struct EvolutionConfig: Sendable, Codable {
    /// Probability that each weight/bias is mutated in a child.
    public var mutationRate: Float = 0.05
    /// Std-dev of the Gaussian noise added to a mutated weight.
    public var mutationStrength: Float = 0.2
    /// Chance that each gene is mutated in a child (bool genes flip).
    public var genomeMutationRate: Float = 0.03
    /// Std-dev of gene noise, as a fraction of the gene's range.
    public var genomeMutationStrength: Float = 0.1
    /// Population floor: below this, new organisms are seeded from the hall of fame.
    public var minPopulation = 20
    /// Population cap: no births while at/above this.
    public var maxPopulation = 200
    public var hallOfFameSize = 20
    public var tournamentSize = 3
    /// Chance that a seeded organism gets a brand-new random brain instead of a hall-of-fame one.
    public var freshBloodChance: Float = 0.1

    public init() {}
}

/// Keeps the best N (brain, genome) pairs ever seen (snapshotted when an organism dies).
/// Used to re-seed the population when it drops below the minimum, so a population crash
/// doesn't throw away everything evolution has found.
public final class HallOfFame {
    public struct Entry {
        public var brain: [Float]
        public var genome: [Float]
        public var fitness: Float
        public var generation: Int32
    }

    public private(set) var entries: [Entry] = []
    let capacity: Int

    init(capacity: Int) { self.capacity = capacity }

    public var best: Entry? { entries.first }

    /// Adds the organism if it beats the current worst entry (or there's room). Stores copies.
    func consider(brain: UnsafePointer<Float>, genome: UnsafePointer<Float>, fitness: Float, generation: Int32) {
        guard capacity > 0 else { return }
        if entries.count >= capacity, let worst = entries.last, fitness <= worst.fitness { return }
        entries.append(Entry(
            brain: Array(UnsafeBufferPointer(start: brain, count: Brain.paramCount)),
            genome: Array(UnsafeBufferPointer(start: genome, count: CREATURE_GENOME.count)),
            fitness: fitness, generation: generation
        ))
        entries.sort { $0.fitness > $1.fitness }
        if entries.count > capacity { entries.removeLast(entries.count - capacity) }
    }

    /// Replaces all entries (loading a save). Keeps them sorted and capped.
    func restore(_ list: [Entry]) {
        entries = Array(list.sorted { $0.fitness > $1.fitness }.prefix(capacity))
    }

    /// Tournament selection: best of `size` random entries.
    func select(_ size: Int, _ random: Random) -> Entry? {
        guard !entries.isEmpty else { return nil }
        var winner: Entry?
        for _ in 0 ..< max(1, size) {
            let candidate = entries[random.index(entries.count)]
            if winner == nil || candidate.fitness > winner!.fitness { winner = candidate }
        }
        return winner
    }
}

public struct EvolutionTotals: Sendable, Codable {
    public var births = 0
    public var deaths = 0
    public var seeded = 0
    /// Sum of ages at death (for the average age at death).
    public var deathAge: Double = 0
}

public struct EvolutionStats: Sendable {
    public var tick = 0
    public var population = 0
    public var totals = EvolutionTotals()
    public var maxGeneration: Int32 = 0
    public var avgGeneration: Float = 0
    public var avgAge: Float = 0
    public var bestFitness: Float = 0
}

/// Continuous (steady-state) evolution: no generations or rounds.
/// - creatures die when energy hits 0 → recorded in the hall of fame, removed
/// - creatures reproduce when they decide to (brain) and can afford it: child = mutated copy of
///   brain + genome, placed next to the parent, paid for by the parent
/// - if the population falls below `minPopulation`, it's topped up from the hall of fame
///   (or with brand-new random creatures)
public final class Evolution {
    public var config: EvolutionConfig
    public let hallOfFame: HallOfFame
    public private(set) var tick = 0
    public private(set) var totals = EvolutionTotals()

    // unowned(unsafe): the Simulation owns everything and outlives the systems; a safe `unowned`
    // costs an atomic refcount operation on every access
    private unowned(unsafe) let c: Creatures
    private unowned(unsafe) let physics: Physics
    private unowned(unsafe) let map: BiomeMap
    private unowned(unsafe) let behaviour: CreatureSystem
    private unowned(unsafe) let random: Random
    /// Largest possible newborn + margin, so any genome fits the spot found.
    private let spawnRadius = BIRTH_SIZE.max + 1

    init(config: EvolutionConfig, creatures: Creatures, physics: Physics, map: BiomeMap, behaviour: CreatureSystem, random: Random) {
        self.config = config
        hallOfFame = HallOfFame(capacity: config.hallOfFameSize)
        c = creatures
        self.physics = physics
        self.map = map
        self.behaviour = behaviour
        self.random = random
    }

    /// Initial population of random creatures.
    func seed(_ count: Int) {
        for _ in 0 ..< count { seedOne(fromHallOfFame: false) }
    }

    /// Deaths → births → re-seeding. Serial (random numbers, structural changes).
    func step() {
        tick += 1
        let n = c.count

        // Deaths: remember the good ones
        var dead = 0
        var r = c.refs()
        for i in 0 ..< n where !r.alive[i] || r.energy[i] <= 0 {
            r.alive[i] = false
            hallOfFame.consider(brain: r.brain + i * Brain.paramCount, genome: c.genome.row(i),
                                fitness: r.age[i] + Float(c.offspring[i]) * 300, generation: c.generation[i])
            totals.deathAge += Double(r.age[i])
            dead += 1
        }
        totals.deaths += dead

        // Births (children are appended after slot n, so this loop only visits parents)
        var population = n - dead
        for i in 0 ..< n {
            if population >= config.maxPopulation { break }
            guard r.alive[i], r.wantsToReproduce[i] else { continue }
            // Cheap gates first: the call below passes class refs (retain/release per call)
            let gn = r.genes[i]
            guard r.radius[i] >= gn.matureSize, r.energy[i] > Float(gn.litterMax) * gn.childCost else { continue }
            let wanted = behaviour.litterSize(i, r, random)
            guard wanted > 0 else { continue }
            let litter = min(wanted, config.maxPopulation - population)
            for _ in 0 ..< litter { reproduce(i) }
            population += litter
            r = c.refs() // the store may have grown (new buffers)
        }

        // Remove the dead (swap-remove from the back keeps it O(dead))
        var i = 0
        while i < c.count {
            if r.alive[i] { i += 1 } else { c.remove(i) }
        }

        while c.count < config.minPopulation { seedOne(fromHallOfFame: true) }
    }

    /// Loading a save.
    func restore(tick: Int, totals: EvolutionTotals, hallOfFame entries: [HallOfFame.Entry]) {
        self.tick = tick
        self.totals = totals
        hallOfFame.restore(entries)
    }

    public func stats() -> EvolutionStats {
        var s = EvolutionStats()
        s.tick = tick
        s.population = c.count
        s.totals = totals
        var genSum: Float = 0, ageSum: Float = 0
        for i in 0 ..< c.count {
            s.maxGeneration = max(s.maxGeneration, c.generation[i])
            genSum += Float(c.generation[i])
            ageSum += c.age[i]
        }
        let d = Float(max(1, c.count))
        s.avgGeneration = genSum / d
        s.avgAge = ageSum / d
        s.bestFitness = hallOfFame.best?.fitness ?? 0
        return s
    }

    /// One child: mutated copy of the parent's brain + genome, next to the parent.
    private func reproduce(_ parent: Int) {
        let child = c.allocate()
        c.brain.row(child).update(from: c.brain.row(parent), count: Brain.paramCount)
        c.genome.row(child).update(from: c.genome.row(parent), count: CREATURE_GENOME.count)
        mutate(child)
        c.offspring[parent] += 1
        totals.births += 1

        // Next to the parent (physics pushes them apart), colour drifts slightly
        let px = c.posX[parent], py = c.posY[parent]
        let reach = c.radius[parent] + BIRTH_SIZE.max * 2
        let spot = findFreeSpot(attempts: 30) {
            SIMD2(px + self.random.range(-reach, reach), py + self.random.range(-reach, reach))
        } ?? SIMD2(px, py)
        let hue = (c.hue[parent] + random.range(-8, 8) + 360).truncatingRemainder(dividingBy: 360)
        born(child, at: spot, generation: c.generation[parent] + 1, hue: hue)
        // Parent pays for the child's body and starting store — energy is conserved, not created
        c.energy[parent] -= c.genes[child].childCost
    }

    private func seedOne(fromHallOfFame: Bool) {
        totals.seeded += 1
        let i = c.allocate()
        var generation: Int32 = 0
        let entry = fromHallOfFame && random.float() >= config.freshBloodChance
            ? hallOfFame.select(config.tournamentSize, random) : nil
        if let entry {
            entry.brain.withUnsafeBufferPointer { c.brain.row(i).update(from: $0.baseAddress!, count: Brain.paramCount) }
            entry.genome.withUnsafeBufferPointer { c.genome.row(i).update(from: $0.baseAddress!, count: CREATURE_GENOME.count) }
            mutate(i)
            generation = entry.generation + 1
        } else {
            Brain.randomize(c.brain.row(i), random)
            freshGenome(c.genome.row(i), random)
        }

        // Seeded creatures start where their body works best: swimmers in the river, walkers on land
        born(i, at: SIMD2(0, 0), generation: generation, hue: random.float() * 360)
        let swimmer = c.motion[i * Biome.count + Int(Biome.deep)].maxSpeed > c.motion[i * Biome.count + Int(Biome.meadow)].maxSpeed
        let w = map.width, h = map.height
        let spot = findFreeSpot(attempts: 80) {
            let p = SIMD2(self.random.range(0, w), self.random.range(0, h))
            let b = self.map.biomeAt(p.x, p.y)
            let water = b == Biome.deep || b == Biome.shallow
            return water == swimmer ? p : nil
        } ?? SIMD2(w / 2, h / 2)
        c.posX[i] = spot.x
        c.posY[i] = spot.y
    }

    private func born(_ i: Int, at p: SIMD2<Float>, generation: Int32, hue: Float) {
        c.born(i, x: p.x, y: p.y, generation: generation, hue: hue,
               angle: random.float() * 2 * .pi,
               thinkIn: Int32(random.int(0, Int(behaviour.tuning.thinkEvery) - 1)),
               gait: random.float())
    }

    private func mutate(_ i: Int) {
        Brain.mutate(c.brain.row(i), rate: config.mutationRate, strength: config.mutationStrength, random)
        CREATURE_GENOME.mutate(c.genome.row(i),
                               MutationOptions(rate: config.genomeMutationRate, strength: config.genomeMutationStrength),
                               random)
    }

    /// Tries random candidates until one isn't inside an obstacle.
    private func findFreeSpot(attempts: Int, _ candidate: () -> SIMD2<Float>?) -> SIMD2<Float>? {
        for _ in 0 ..< attempts {
            guard let p = candidate() else { continue }
            if !physics.isBlocked(radius: spawnRadius, p.x, p.y) { return p }
        }
        return nil
    }
}
