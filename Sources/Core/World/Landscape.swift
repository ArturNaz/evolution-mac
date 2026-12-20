import Foundation

/// Static features. They never move, so they live in a plain array + a grid built once.
public enum FeatureKind: UInt8, Sendable, BitwiseCopyable {
    /// Tree trunk (forest). Blocks movement and sight. Some trees drop fruit.
    case trunk
    /// Large rock (rocks biome). Moss grows at its foot.
    case boulder
    /// Tall reed (swamp): rays stop at it, bodies pass through.
    case reed

    public var isSolid: Bool { self != .reed }
}

public struct Feature: BitwiseCopyable, Sendable {
    public var x: Float
    public var y: Float
    public var radius: Float
    public var kind: FeatureKind
    public var fruiting: Bool
}

/// Where food comes from — handed to the FoodSystem.
public struct FoodSites {
    /// Fruit-dropping trees (forest).
    public var trees: [SIMD2<Float>] = []
    /// Oases: rich food sources in the desert.
    public var oases: [SIMD2<Float>] = []
    /// Fixed spots where grass regrows (meadow).
    public var grass: [SIMD2<Float>] = []
    /// Fixed spots at the foot of boulders where moss regrows (rocks).
    public var moss: [SIMD2<Float>] = []
    /// Fixed spots on the shallow river bed where algae regrow.
    public var algae: [SIMD2<Float>] = []
}

/// Places the static landscape (trunks, boulders, reeds, oases) for a map.
/// Deterministic: same map seed → same world, so saves only store the seed.
public enum Landscape {
    public static func build(_ map: BiomeMap) -> (features: [Feature], sites: FoodSites) {
        var rng = Mulberry32(seed: map.seed &+ 101)
        var features: [Feature] = []
        var sites = FoodSites()

        // Oases first: they turn a patch of desert into meadow (grass + a food source)
        var desertCells = 0
        for i in 0 ..< map.cols * map.rows where map.biome[i] == Biome.desert { desertCells += 1 }
        let oasisCount = max(2, Int((Float(desertCells) * MAP_CELL * MAP_CELL / 180_000).rounded()))
        for _ in 0 ..< oasisCount {
            guard let p = map.randomPoint(in: Biome.desert, attempts: 200, { rng.next() }) else { break }
            map.paintCircle(p.x, p.y, 34, Biome.meadow)
            sites.oases.append(p)
        }

        // Jittered grid: natural-looking scatter with guaranteed gaps between items
        scatter(map, &rng, Biome.forest, spacing: 30, chance: 0.85) { x, y, rng in
            let radius = Float(3 + rng.next() * 5)
            let fruiting = rng.next() < 0.3
            features.append(Feature(x: x, y: y, radius: radius, kind: .trunk, fruiting: fruiting))
            if fruiting { sites.trees.append(SIMD2(x, y)) }
        }

        scatter(map, &rng, Biome.rocks, spacing: 64, chance: 0.8) { x, y, rng in
            let radius = Float(16 + rng.next() * 18)
            features.append(Feature(x: x, y: y, radius: radius, kind: .boulder, fruiting: false))
            // Moss at the foot of the rock
            for _ in 0 ..< 3 {
                let a = Float(rng.next() * 2 * .pi)
                let r = radius + 5
                sites.moss.append(SIMD2(x + cos(a) * r, y + sin(a) * r))
            }
        }

        scatter(map, &rng, Biome.swamp, spacing: 18, chance: 0.55) { x, y, _ in
            features.append(Feature(x: x, y: y, radius: 2.5, kind: .reed, fruiting: false))
        }

        scatter(map, &rng, Biome.meadow, spacing: 30, chance: 1) { x, y, _ in sites.grass.append(SIMD2(x, y)) }

        scatter(map, &rng, Biome.shallow, spacing: 40, chance: 1) { x, y, _ in sites.algae.append(SIMD2(x, y)) }

        return (features, sites)
    }

    /// Calls `place` on a jittered grid of `spacing` inside `biome`, with probability `chance`.
    private static func scatter(
        _ map: BiomeMap, _ rng: inout Mulberry32, _ biome: UInt8, spacing: Float, chance: Double,
        _ place: (Float, Float, inout Mulberry32) -> Void
    ) {
        let jitter = spacing * 0.35
        var y = spacing / 2
        while y < map.height {
            var x = spacing / 2
            while x < map.width {
                defer { x += spacing }
                if rng.next() >= chance { continue }
                let px = x + Float(rng.next() * 2 - 1) * jitter
                let py = y + Float(rng.next() * 2 - 1) * jitter
                if px < 0 || py < 0 || px >= map.width || py >= map.height { continue }
                if map.biomeAt(px, py) != biome { continue }
                place(px, py, &rng)
            }
            y += spacing
        }
    }
}
