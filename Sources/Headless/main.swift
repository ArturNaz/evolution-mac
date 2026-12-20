import Foundation
import Core

/// Headless run: builds a world, steps it and prints population stats.
/// Usage: Headless [ticks] [width] [height]
let args = CommandLine.arguments
let ticks = args.count > 1 ? Int(args[1]) ?? 3000 : 3000
let width = args.count > 2 ? Float(args[2]) ?? 7680 : 7680
let height = args.count > 3 ? Float(args[3]) ?? 4320 : 4320

let t0 = Date()
let sim = Simulation(SimulationConfig(width: width, height: height), seed: 42)
print(String(format: "world %.0f×%.0f, setup %.2fs, creatures %d, food %d, features %d",
             width, height, Date().timeIntervalSince(t0), sim.creatures.count, sim.food.count, sim.physics.features.count))

var last = Date()
var lastTick = 0
for t in 1 ... ticks {
    sim.step()
    if t % 500 == 0 || t == ticks {
        let now = Date()
        let ms = now.timeIntervalSince(last) * 1000 / Double(t - lastTick)
        last = now
        lastTick = t
        let s = sim.evolution.stats()
        let m = sim.metrics.current()
        print(String(format: "t=%5d pop=%5d food=%5d births=%6d deaths=%6d seeded=%5d gen max %d avg %.1f  eaten/1k %.1f  %.2f ms/tick",
                     t, s.population, sim.food.count, s.totals.births, s.totals.deaths, s.totals.seeded,
                     s.maxGeneration, s.avgGeneration, m.eatenPerCreature1k, ms))
        let total = sim.phaseTime.reduce(0, +)
        print("   phases %: " + Simulation.phaseNames.enumerated()
            .map { String(format: "%@ %.0f%% %.3fms", $0.element, sim.phaseTime[$0.offset] / total * 100, sim.phaseTime[$0.offset] * 1000 / Double(t)) }.joined(separator: ", "))
    }
}

// Save → load round trip
let t1 = Date()
let save = sim.makeSave()
let data = try! JSONEncoder().encode(save)
let decoded = try! JSONDecoder().decode(SaveData.self, from: data)
let restored = Simulation(restoring: decoded)
print(String(format: "save: %.1f MB, encode+decode+restore %.2fs", Double(data.count) / 1e6, Date().timeIntervalSince(t1)))
let a = sim.evolution.stats(), b = restored.evolution.stats()
print("original: pop \(a.population) tick \(a.tick) births \(a.totals.births) gen \(a.maxGeneration) best \(a.bestFitness) hof \(sim.evolution.hallOfFame.entries.count)")
print("restored: pop \(b.population) tick \(b.tick) births \(b.totals.births) gen \(b.maxGeneration) best \(b.bestFitness) hof \(restored.evolution.hallOfFame.entries.count) map \(restored.map.seed == sim.map.seed)")
for k in 0 ..< 500 {
    restored.step(); sim.step()
    if k % 50 == 0 || k < 5 { print("  +\(k): orig pop \(sim.creatures.count)  restored pop \(restored.creatures.count)") }
}
let r = restored.evolution.stats()
print("restored +500 ticks: pop \(r.population) births \(r.totals.births) gen \(r.maxGeneration)")
