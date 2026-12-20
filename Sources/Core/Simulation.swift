import Foundation

/// Population limits for a 1000×700 world; they scale with the world's area,
/// so density stays the same on any world size.
public let REFERENCE_AREA: Float = 1000 * 700

public struct SimulationConfig: Sendable {
    public var width: Float
    public var height: Float
    /// Landscape seed (biomes, river, trees…); random if nil.
    public var mapSeed: UInt32?
    /// Population at REFERENCE_AREA; scaled by area.
    public var minPopulationPerReference = 40
    public var maxPopulationPerReference = 600
    public var evolution = EvolutionConfig()
    public var foodAbundance: Float = 1
    public var tuning = SimTuning()
    /// false = no creatures (a save brings its own). Food and landscape are always built.
    public var populate = true
    /// Grow the starting food (off when a save brings its own).
    public var populateFood = true

    public init(width: Float, height: Float) {
        self.width = width
        self.height = height
    }
}

/// Composition root + tick loop. Builds the landscape, then plugs in food, creatures, evolution
/// and metrics.
///
/// Tick phases:
/// 0. grid snapshot of creatures (serial, counting sort); food every few ticks
/// 1. creatures (PARALLEL): biome → think every N ticks (rays + brain) → turn, steer, integrate,
///    drift, metabolize, grow. Each touches only its own slot; rays read the grids snapshot.
/// 2. physics (serial): push bodies apart, eat food (broad phase = the snapshot + a margin).
/// 3. food (serial): regrowth, drops, streams, drift.
/// 4. evolution (serial): deaths, births, re-seeding.
/// 5. metrics.
public final class Simulation {
    public let config: SimulationConfig
    public let map: BiomeMap
    public let creatures = Creatures()
    public let foodPool = FoodPool()
    public let physics: Physics
    public let food: FoodSystem
    public let evolution: Evolution
    public let metrics = MetricsSystem()
    let behaviour: CreatureSystem
    let random: Random
    public internal(set) var tick = 0

    public var width: Float { config.width }
    public var height: Float { config.height }

    public var tuning: SimTuning {
        get { behaviour.tuning }
        set { behaviour.tuning = newValue }
    }

    public init(_ config: SimulationConfig, seed: UInt64 = UInt64.random(in: 0 ... .max)) {
        var config = config
        let k = config.width * config.height / REFERENCE_AREA
        config.evolution.minPopulation = Int((Float(config.minPopulationPerReference) * k).rounded())
        config.evolution.maxPopulation = Int((Float(config.maxPopulationPerReference) * k).rounded())
        self.config = config
        random = Random(seed: seed)

        // Landscape: biomes + river, then trunks / boulders / reeds / oases
        map = BiomeMap(width: config.width, height: config.height, seed: config.mapSeed ?? UInt32(random.next() >> 33))
        let (features, sites) = Landscape.build(map)
        physics = Physics(width: config.width, height: config.height, features: features, creatures: creatures, food: foodPool)

        food = FoodSystem(pool: foodPool, map: map, sites: sites, random: random)
        food.abundance = config.foodAbundance
        food.physics = physics
        if config.populateFood { food.populate() }

        behaviour = CreatureSystem(creatures: creatures, physics: physics, map: map)
        behaviour.tuning = config.tuning
        evolution = Evolution(config: config.evolution, creatures: creatures, physics: physics, map: map, behaviour: behaviour, random: random)
        physics.rebuildDynamic()
        if config.populate { evolution.seed(config.evolution.minPopulation) }
        physics.rebuildDynamic()
    }

    public static let phaseNames = ["grid", "foodGrid", "creatures", "collide", "food", "evolution", "metrics"]
    /// Accumulated seconds per phase (see `phaseNames`).
    public private(set) var phaseTime = [Double](repeating: 0, count: Simulation.phaseNames.count)

    public func step() {
        tick += 1
        var t = DispatchTime.now().uptimeNanoseconds
        func lap(_ k: Int) {
            let n = DispatchTime.now().uptimeNanoseconds
            phaseTime[k] += Double(n - t) / 1e9
            t = n
        }
        // Snapshot of positions (slots changed in the last evolution step); food less often
        physics.rebuildDynamic()
        lap(0)
        if tick % Physics.foodGridEvery == 0 { physics.rebuildFood() }
        lap(1)
        let behaviour = self.behaviour
        Parallel.forEach(creatures.count) { behaviour.update($0) }
        lap(2)
        _ = physics.resolve()
        lap(3)

        food.update()
        lap(4)
        evolution.step()
        lap(5)
        metrics.update(evolution: evolution, food: food, population: creatures.count)
        lap(6)
    }
}
