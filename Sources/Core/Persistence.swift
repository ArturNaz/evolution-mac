import Foundation

/// Everything needed to continue a run after a restart. Food is not saved (it regrows on load);
/// the landscape is rebuilt from `mapSeed`. Genes are matched by NAME, so saves survive adding or
/// removing genes (new ones get defaults). Brains must match the current architecture, otherwise
/// that creature gets a fresh random brain.
public struct SaveData: Codable {
    public static let currentVersion = 1

    public var version = SaveData.currentVersion
    public var savedAt = Date()
    public var width: Float
    public var height: Float
    public var mapSeed: UInt32
    public var tick: Int
    public var evolutionTick: Int
    public var totals: EvolutionTotals
    public var evolution: EvolutionConfig
    public var foodAbundance: Float
    public var tuning: SimTuning
    /// Gene names in the order the genome arrays below use.
    public var geneNames: [String]
    public var brainParams: Int
    public var hallOfFame: [SavedGenome]
    public var creatures: [SavedCreature]
    public var history: [MetricsSystem.HistoryPoint]
    public var historyEvery: Int
    /// Live food (optional: older saves regrow food from scratch).
    public var food: [SavedFood]?

    public struct SavedGenome: Codable {
        /// Float32 weights, raw bytes (base64 in JSON — ~4× smaller than a number list).
        public var brain: Data
        public var genome: Data
        public var fitness: Float
        public var generation: Int32
    }

    public struct SavedCreature: Codable {
        public var x, y, angle, energy, age, radius, hue: Float
        public var generation, offspring, eaten: Int32
        public var brain: Data
        public var genome: Data
        /// Brain memory cells (optional: older saves start with empty memory).
        public var memory: Data?
    }
}

extension Simulation {
    /// Snapshot of the run. Call while the simulation isn't stepping.
    public func makeSave() -> SaveData {
        let c = creatures
        var saved: [SaveData.SavedCreature] = []
        saved.reserveCapacity(c.count)
        for i in 0 ..< c.count {
            saved.append(SaveData.SavedCreature(
                x: c.posX[i], y: c.posY[i], angle: c.angle[i], energy: c.energy[i], age: c.age[i],
                radius: c.radius[i], hue: c.hue[i],
                generation: c.generation[i], offspring: c.offspring[i], eaten: c.eaten[i],
                brain: Data(bytes: c.brain.row(i), count: Brain.paramCount * 4),
                genome: Data(bytes: c.genome.row(i), count: CREATURE_GENOME.count * 4),
                memory: Data(bytes: c.memory.row(i), count: Brain.memory * 4)
            ))
        }
        let hof = evolution.hallOfFame.entries.map { e in
            SaveData.SavedGenome(
                brain: e.brain.withUnsafeBytes { Data($0) },
                genome: e.genome.withUnsafeBytes { Data($0) },
                fitness: e.fitness, generation: e.generation
            )
        }
        return SaveData(
            width: width, height: height, mapSeed: map.seed, tick: tick,
            evolutionTick: evolution.tick, totals: evolution.totals, evolution: evolution.config,
            foodAbundance: food.abundance, tuning: tuning,
            geneNames: CREATURE_GENOME.specs.map(\.name), brainParams: Brain.paramCount,
            hallOfFame: hof, creatures: saved,
            history: metrics.history, historyEvery: metrics.historyEvery,
            food: food.snapshot()
        )
    }

    /// Rebuilds a run from a save: same landscape (seed), fresh food, saved creatures and evolution state.
    public convenience init(restoring save: SaveData) {
        var config = SimulationConfig(width: save.width, height: save.height)
        config.mapSeed = save.mapSeed
        config.populate = false
        config.populateFood = save.food == nil
        config.foodAbundance = save.foodAbundance
        config.tuning = save.tuning
        config.evolution = save.evolution
        self.init(config)
        // Population limits from the save win over the area-scaled defaults
        evolution.config = save.evolution
        tick = save.tick

        let names = save.geneNames
        let remap = names.map { name in CREATURE_GENOME.specs.firstIndex { $0.name == name } }
        let brainOK = save.brainParams == Brain.paramCount

        /// Saved genome bytes → current schema (by name; missing genes keep their defaults).
        func loadGenome(_ data: Data, into g: UnsafeMutablePointer<Float>) {
            CREATURE_GENOME.defaults(g, random)
            data.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: Float.self)
                for (k, target) in remap.enumerated() where k < values.count {
                    if let t = target, values[k].isFinite { g[t] = min(1, max(0, values[k])) }
                }
            }
        }
        func loadBrain(_ data: Data, into p: UnsafeMutablePointer<Float>) {
            if brainOK && data.count == Brain.paramCount * 4 {
                data.withUnsafeBytes { p.update(from: $0.bindMemory(to: Float.self).baseAddress!, count: Brain.paramCount) }
            } else {
                Brain.randomize(p, random)
            }
        }

        var entries: [HallOfFame.Entry] = []
        let g = UnsafeMutablePointer<Float>.allocate(capacity: CREATURE_GENOME.count)
        let b = UnsafeMutablePointer<Float>.allocate(capacity: Brain.paramCount)
        defer { g.deallocate(); b.deallocate() }
        for e in save.hallOfFame {
            loadGenome(e.genome, into: g)
            loadBrain(e.brain, into: b)
            entries.append(HallOfFame.Entry(
                brain: Array(UnsafeBufferPointer(start: b, count: Brain.paramCount)),
                genome: Array(UnsafeBufferPointer(start: g, count: CREATURE_GENOME.count)),
                fitness: e.fitness, generation: e.generation
            ))
        }
        evolution.restore(tick: save.evolutionTick, totals: save.totals, hallOfFame: entries)

        let c = creatures
        for s in save.creatures {
            let i = c.allocate()
            loadBrain(s.brain, into: c.brain.row(i))
            loadGenome(s.genome, into: c.genome.row(i))
            c.born(i, x: min(max(s.x, 0), width), y: min(max(s.y, 0), height), generation: s.generation, hue: s.hue,
                   angle: s.angle, thinkIn: Int32(random.int(0, Int(tuning.thinkEvery) - 1)), gait: random.float())
            c.setSize(i, s.radius)
            c.age[i] = s.age
            c.energy[i] = min(s.energy, c.maxEnergy[i])
            c.offspring[i] = s.offspring
            c.eaten[i] = s.eaten
            if brainOK, let m = s.memory, m.count == Brain.memory * 4 {
                m.withUnsafeBytes { c.memory.row(i).update(from: $0.bindMemory(to: Float.self).baseAddress!, count: Brain.memory) }
            }
        }
        if let saved = save.food { food.restore(saved) }
        metrics.restore(history: save.history, every: save.historyEvery)
        physics.rebuildDynamic()
    }
}

public struct SavedFood: Codable {
    public var x, y: Float
    public var kind: UInt8
    /// Ticks until it disappears on its own; -1 = never.
    public var expiresIn: Int
    public var drifting: Bool
    public var origin: UInt8
    public var originIndex: Int32
}

/// Reads/writes saves as JSON in Application Support (atomic writes: a crash mid-save keeps the old file).
public enum SaveStore {
    /// Debug/tests: env EVO_SAVE_DIR=/some/dir keeps saves away from the real one.
    public static var url: URL {
        let dir = ProcessInfo.processInfo.environment["EVO_SAVE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Evolution", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("save.json")
    }

    public static func write(_ save: SaveData) throws {
        let data = try JSONEncoder().encode(save)
        try data.write(to: url, options: .atomic)
    }

    public static func read() -> SaveData? {
        guard let data = try? Data(contentsOf: url),
              let save = try? JSONDecoder().decode(SaveData.self, from: data),
              save.version <= SaveData.currentVersion else { return nil }
        return save
    }

    /// Renames the current save to save-backup-<date>.json (nothing is deleted).
    public static func backup() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let dest = url.deletingLastPathComponent().appendingPathComponent("save-backup-\(f.string(from: Date())).json")
        try? FileManager.default.moveItem(at: url, to: dest)
    }

    public static func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}
