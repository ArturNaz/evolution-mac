import Foundation
import AppKit
import Core
import Render

/// The app's view-model: owns the simulation thread, publishes numbers for the panel ~4 times a
/// second, applies settings, saves (autosave + on quit) and restores the last run on launch.
final class SimController: ObservableObject {
    static let worldSize = SIMD2<Float>(7680, 4320)
    static let autosaveEvery: TimeInterval = 60

    let runner: SimRunner
    private(set) weak var renderer: Renderer?

    // Run controls
    @Published var paused = false { didSet { runner.paused = paused } }
    @Published var turbo = false { didSet { runner.turbo = turbo } }
    /// ×1 = 60 ticks per second.
    @Published var speed = 1 { didSet { runner.ticksPerSecond = 60 * speed } }

    // Simulation settings (applied under the lock)
    @Published var thinkEvery: Double = 2 { didSet { apply { $0.tuning.thinkEvery = Int32(self.thinkEvery) } } }
    @Published var foodAbundance: Double = 1 { didSet { apply { $0.food.abundance = Float(self.foodAbundance) } } }
    @Published var maxPopulation: Double = 1000 { didSet { apply { $0.evolution.config.maxPopulation = Int(self.maxPopulation) } } }
    @Published var mutationRate: Double = 0.05 { didSet { apply { $0.evolution.config.mutationRate = Float(self.mutationRate) } } }
    @Published var mutationStrength: Double = 0.2 { didSet { apply { $0.evolution.config.mutationStrength = Float(self.mutationStrength) } } }
    @Published var geneMutationRate: Double = 0.03 { didSet { apply { $0.evolution.config.genomeMutationRate = Float(self.geneMutationRate) } } }

    // View toggles
    @Published var showRays = false { didSet { renderer?.options.rays = showRays } }
    @Published var showEnergy = true { didSet { renderer?.options.energyBars = showEnergy } }
    @Published var showPanel = true
    @Published var showMinimap = true

    // Published snapshots for the UI
    @Published private(set) var stats = HUDStats()
    @Published private(set) var history: [MetricsSystem.HistoryPoint] = []
    @Published private(set) var traits = TraitStats()
    @Published private(set) var biomes: [Int] = Array(repeating: 0, count: Biome.count)
    @Published private(set) var dots = MinimapDots()
    @Published private(set) var lastSaved: Date?
    /// Share of the map covered by each biome (for the handbook).
    @Published private(set) var coverage: [Float] = Array(repeating: 0, count: Biome.count)
    /// Bumped to ask the UI to open the handbook window (key I).
    @Published var handbookRequests = 0
    /// Biome map picture for the minimap (one pixel per map cell).
    @Published private(set) var mapImage: CGImage?
    private(set) var worldSize = SimController.worldSize

    private var timers: [Timer] = []
    private var lastPublish = Date()
    private var framesSincePublish = 0
    /// Settings changes are ignored while we copy them FROM the simulation (load / new world).
    private var syncing = false
    private var logStats = false

    init() {
        let sim: Simulation
        if let save = SaveStore.read(), save.brainParams != Brain.paramCount {
            // The brain's shape changed (new inputs/outputs): old brains can't be used. Keep the old
            // run as a backup file and start a new world.
            SaveStore.backup()
        }
        if let save = SaveStore.read() {
            sim = Simulation(restoring: save)
            lastSaved = save.savedAt
        } else {
            sim = Simulation(SimulationConfig(width: Self.worldSize.x, height: Self.worldSize.y))
        }
        runner = SimRunner(sim)
        syncSettings(from: sim)
        mapImage = Self.makeMapImage(sim.map)
        coverage = sim.map.coverage()
        worldSize = SIMD2(sim.width, sim.height)

        timers.append(Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.publish() })
        timers.append(Timer.scheduledTimer(withTimeInterval: Self.autosaveEvery, repeats: true) { [weak self] _ in self?.save() })
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.save(synchronously: true)
        }
    }

    /// The current world (for building the renderer).
    var currentSimulation: Simulation { runner.read { $0 } }

    func attach(_ renderer: Renderer) {
        self.renderer = renderer
        renderer.options.rays = showRays
        renderer.options.energyBars = showEnergy
        // The frame reads the world under the simulation's lock (waits one tick at most)
        renderer.onFrame = { [weak self] in
            self?.runner.beginRead()
            self?.framesSincePublish += 1
        }
        renderer.afterBuild = { [weak self] in self?.runner.endRead() }
        applyDebugEnvironment(renderer)
    }

    private func apply(_ change: @escaping (Simulation) -> Void) {
        guard !syncing else { return }
        runner.read(change)
    }

    private func syncSettings(from sim: Simulation) {
        syncing = true
        defer { syncing = false }
        thinkEvery = Double(sim.tuning.thinkEvery)
        foodAbundance = Double(sim.food.abundance)
        maxPopulation = Double(sim.evolution.config.maxPopulation)
        mutationRate = Double(sim.evolution.config.mutationRate)
        mutationStrength = Double(sim.evolution.config.mutationStrength)
        geneMutationRate = Double(sim.evolution.config.genomeMutationRate)
    }

    /// Range for the max-population slider (scaled with the world's area).
    var maxPopulationRange: ClosedRange<Double> {
        let k = Double(worldSize.x * worldSize.y / REFERENCE_AREA)
        return (50 * k).rounded() ... (1500 * k).rounded()
    }

    // MARK: - Publishing

    private func publish() {
        let now = Date()
        let dt = now.timeIntervalSince(lastPublish)
        lastPublish = now
        let (ticks, busy) = runner.takeCounters()
        let frames = framesSincePublish
        framesSincePublish = 0
        let shapes = renderer?.shapeCount ?? 0
        let wantDots = showMinimap

        runner.read { sim in
            let s = sim.evolution.stats()
            let m = sim.metrics.current()
            stats = HUDStats(
                tick: s.tick, population: s.population, food: sim.food.count,
                maxGeneration: Int(s.maxGeneration), avgGeneration: s.avgGeneration,
                births: s.totals.births, deaths: s.totals.deaths, seeded: s.totals.seeded,
                bestFitness: s.bestFitness,
                eatenPer1k: m.eatenPerCreature1k, birthsPer100Food: m.birthsPer100Food, ageAtDeath: m.ageAtDeath,
                ticksPerSecond: Double(ticks) / dt,
                msPerTick: ticks > 0 ? busy * 1000 / Double(ticks) : 0,
                fps: Double(frames) / dt,
                shapes: shapes
            )
            if history.count != sim.metrics.history.count || history.last?.tick != sim.metrics.history.last?.tick {
                history = sim.metrics.history
            }
            traits = sim.traitStats()
            biomes = sim.biomeCounts()
            if wantDots { dots = MinimapDots(sim) }
        }
        if logStats {
            let line = String(format: "tick %d pop %d food %d | %.0f ticks/s %.2f ms/tick %.0f fps %d shapes\n",
                              stats.tick, stats.population, stats.food, stats.ticksPerSecond, stats.msPerTick, stats.fps, stats.shapes)
            FileHandle.standardError.write(line.data(using: .utf8)!)
        }
    }

    // MARK: - Save / load / new world

    /// Snapshot under the lock (fast), encode + write off the main thread.
    func save(synchronously: Bool = false) {
        let data = runner.read { $0.makeSave() }
        let write = {
            do {
                try SaveStore.write(data)
                DispatchQueue.main.async { self.lastSaved = data.savedAt }
            } catch {
                NSLog("Save failed: \(error)")
            }
        }
        if synchronously { write() } else { DispatchQueue.global(qos: .utility).async(execute: write) }
    }

    /// Fresh world: new landscape, random creatures. The old run is overwritten by this save.
    func newWorld() {
        let sim = Simulation(SimulationConfig(width: Self.worldSize.x, height: Self.worldSize.y))
        runner.replace(sim)
        renderer?.setSimulation(sim)
        syncSettings(from: sim)
        mapImage = Self.makeMapImage(sim.map)
        coverage = sim.map.coverage()
        worldSize = SIMD2(sim.width, sim.height)
        history = []
        save()
    }

    /// Keys not used by the camera.
    func handleKey(_ key: String) -> Bool {
        switch key {
        case " ": paused.toggle()
        case "t": turbo.toggle()
        case "]", ".": speed = min(64, speed * 2)
        case "[", ",": speed = max(1, speed / 2)
        case "r": showRays.toggle()
        case "b": showEnergy.toggle()
        case "h": showPanel.toggle()
        case "m": showMinimap.toggle()
        case "i": handbookRequests += 1
        default: return false
        }
        return true
    }

    /// Centre the camera on a world point (minimap clicks).
    func lookAt(_ p: SIMD2<Float>) {
        renderer?.camera.center = p
    }

    private static func makeMapImage(_ map: BiomeMap) -> CGImage? {
        var pixels = [UInt8](repeating: 255, count: map.cols * map.rows * 4)
        for i in 0 ..< map.cols * map.rows {
            let c = BIOMES[Int(map.biome[i])].color * 255
            pixels[i * 4] = UInt8(c.x); pixels[i * 4 + 1] = UInt8(c.y); pixels[i * 4 + 2] = UInt8(c.z)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: map.cols, height: map.rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: map.cols * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: - Debug hooks

    /// EVO_SNAPSHOT=/path.png [EVO_SNAPSHOT_FRAME=120] [EVO_ZOOM=4] [EVO_TURBO=1] [EVO_RAYS=1] [EVO_LOG=1]
    private func applyDebugEnvironment(_ renderer: Renderer) {
        let env = ProcessInfo.processInfo.environment
        logStats = env["EVO_LOG"] == "1"
        if let path = env["EVO_SNAPSHOT"] {
            renderer.snapshotURL = URL(fileURLWithPath: path)
            renderer.snapshotFrame = Int(env["EVO_SNAPSHOT_FRAME"] ?? "") ?? 120
        }
        if env["EVO_RAYS"] == "1" { showRays = true }
        if env["EVO_TURBO"] == "1" { turbo = true }
        if env["EVO_HANDBOOK"] == "1" { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.handbookRequests += 1 } }
        if let zoom = Float(env["EVO_ZOOM"] ?? "") {
            let center: SIMD2<Float>? = runner.read { sim in
                guard sim.creatures.count > 0 else { return nil }
                let c = sim.creatures.refs()
                var best = 0 // the creature with the most limbs, so there's something to look at
                for i in 0 ..< sim.creatures.count where c.genes[i].limbCount > c.genes[best].limbCount { best = i }
                return SIMD2(c.posX[best], c.posY[best])
            }
            if let center {
                DispatchQueue.main.async {
                    renderer.camera.center = center
                    renderer.camera.zoom = zoom
                }
            }
        }
    }
}

/// Creature positions for the minimap (subsampled when there are very many).
struct MinimapDots {
    var x: [Float] = []
    var y: [Float] = []
    var hue: [Float] = []

    init() {}

    init(_ sim: Simulation) {
        let c = sim.creatures.refs()
        let n = sim.creatures.count
        let step = max(1, n / 4000)
        x.reserveCapacity(n / step + 1); y.reserveCapacity(n / step + 1); hue.reserveCapacity(n / step + 1)
        for i in Swift.stride(from: 0, to: n, by: step) {
            x.append(c.posX[i]); y.append(c.posY[i]); hue.append(c.hue[i])
        }
    }
}

struct HUDStats {
    var tick = 0
    var population = 0
    var food = 0
    var maxGeneration = 0
    var avgGeneration: Float = 0
    var births = 0
    var deaths = 0
    var seeded = 0
    var bestFitness: Float = 0
    var eatenPer1k: Float = 0
    var birthsPer100Food: Float = 0
    var ageAtDeath: Float = 0
    var ticksPerSecond = 0.0
    var msPerTick = 0.0
    var fps = 0.0
    var shapes = 0
}
