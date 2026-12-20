import Foundation

/// Grid cell size in world units. Small enough for wiggly borders, big enough to be cheap.
public let MAP_CELL: Float = 16

public struct RiverPoint: Sendable {
    public var x: Double
    public var y: Double
    public var halfWidth: Double
}

/// Biome grid + river flow field. Generated from a seed, so a save only needs to store the seed.
/// Lookups are O(1), allocation-free and safe to call from many threads (read-only after build).
public final class BiomeMap {
    public let width: Float
    public let height: Float
    public let seed: UInt32
    public let cols: Int
    public let rows: Int
    public let biome: Column<UInt8>
    /// River current per cell (world units per tick of push), 0 outside deep water.
    public let flowX: Column<Float>
    public let flowY: Column<Float>
    /// River centre line, source → mouth.
    public private(set) var river: [RiverPoint] = []
    private let invCell: Float = 1 / MAP_CELL

    public init(width: Float, height: Float, seed: UInt32) {
        self.width = width
        self.height = height
        self.seed = seed
        cols = Int((width / MAP_CELL).rounded(.up))
        rows = Int((height / MAP_CELL).rounded(.up))
        let n = cols * rows
        biome = Column(capacity: n, fill: 0)
        flowX = Column(capacity: n, fill: 0)
        flowY = Column(capacity: n, fill: 0)
        generate()
    }

    @inline(__always) public func cellIndex(_ x: Float, _ y: Float) -> Int {
        var cx = Int((x * invCell).rounded(.down))
        var cy = Int((y * invCell).rounded(.down))
        if cx < 0 { cx = 0 } else if cx >= cols { cx = cols - 1 }
        if cy < 0 { cy = 0 } else if cy >= rows { cy = rows - 1 }
        return cy * cols + cx
    }

    @inline(__always) public func biomeAt(_ x: Float, _ y: Float) -> UInt8 {
        biome[cellIndex(x, y)]
    }

    /// Fraction of the map covered by each biome.
    public func coverage() -> [Float] {
        var counts = [Int](repeating: 0, count: Biome.count)
        let n = cols * rows
        for i in 0 ..< n { counts[Int(biome[i])] += 1 }
        return counts.map { Float($0) / Float(n) }
    }

    /// A random point inside `biome` (nil if not found in `attempts` tries).
    public func randomPoint(in b: UInt8, attempts: Int = 60, _ random: () -> Double) -> SIMD2<Float>? {
        for _ in 0 ..< attempts {
            let x = Float(random()) * width
            let y = Float(random()) * height
            if biomeAt(x, y) == b { return SIMD2(x, y) }
        }
        return nil
    }

    /// Repaints a disc (oases turn desert into meadow). Only while building the landscape.
    func paintCircle(_ cx: Float, _ cy: Float, _ radius: Float, _ b: UInt8) {
        var y = cy - radius
        while y <= cy + radius {
            var x = cx - radius
            while x <= cx + radius {
                if (x - cx) * (x - cx) + (y - cy) * (y - cy) <= radius * radius,
                   x >= 0, y >= 0, x < width, y < height {
                    biome[cellIndex(x, y)] = b
                }
                x += MAP_CELL / 2
            }
            y += MAP_CELL / 2
        }
    }

    /// Lakes (still water) and the streams that join every lake to the river network.
    public private(set) var lakes: [Lake] = []
    public private(set) var streams: [[RiverPoint]] = []

    public struct Lake: Sendable {
        public var x: Double
        public var y: Double
        public var radius: Double
    }

    /// Natural layout by moisture. Water first: a meandering river crosses the world, a few lakes lie
    /// away from it, and narrow streams join each lake to the river or to an already joined lake (so
    /// all water is one connected network — swimmers can move between water worlds). Then by
    /// distance to ANY water: swamp next to it, forest, meadow, desert farthest away. Rocks rise on
    /// high ground near the river's source.
    private func generate() {
        let w = Double(width), h = Double(height)
        var rng = Mulberry32(seed: seed)
        let short = min(w, h)
        let diag = (w * w + h * h).squareRoot()

        // --- River: from one edge to the opposite one, meandering
        let horizontal = w >= h ? rng.next() < 0.8 : rng.next() < 0.2
        var start = horizontal ? (x: -20.0, y: h * (0.25 + rng.next() * 0.5)) : (x: w * (0.25 + rng.next() * 0.5), y: -20.0)
        var end = horizontal ? (x: w + 20, y: h * (0.25 + rng.next() * 0.5)) : (x: w * (0.25 + rng.next() * 0.5), y: h + 20)
        if rng.next() < 0.5 { swap(&start, &end) } // sometimes the source is on the other side

        let meander = ValueNoise(seed: seed &+ 11, scale: 0.35, octaves: 2)
        let dirX = end.x - start.x, dirY = end.y - start.y
        let len = (dirX * dirX + dirY * dirY).squareRoot()
        let nx = -dirY / len, ny = dirX / len
        let amplitude = short * 0.2
        let baseHalf = max(50, min(320, short * 0.085))
        let segments = 80
        river.reserveCapacity(segments + 1)
        for i in 0 ... segments {
            let t = Double(i) / Double(segments)
            let off = (meander(t, 0.5) - 0.5) * 2 * amplitude
            river.append(RiverPoint(
                x: start.x + dirX * t + nx * off,
                y: start.y + dirY * t + ny * off,
                halfWidth: baseHalf * (0.75 + 0.6 * t) // wider downstream
            ))
        }

        /// Distance from a point to a polyline: (distance, half width there, unit tangent, t along it).
        func nearest(_ line: [RiverPoint], _ x: Double, _ y: Double) -> (d: Double, half: Double, tx: Double, ty: Double, t: Double) {
            var best = Double.infinity, bestT = 0.0, bestHalf = 0.0, tx = 0.0, ty = 0.0
            let n = line.count - 1
            for s in 0 ..< n {
                let a = line[s], b = line[s + 1]
                let abx = b.x - a.x, aby = b.y - a.y
                let ab2 = max(1e-9, abx * abx + aby * aby)
                var u = ((x - a.x) * abx + (y - a.y) * aby) / ab2
                u = u < 0 ? 0 : u > 1 ? 1 : u
                let px = a.x + abx * u - x, py = a.y + aby * u - y
                let d2 = px * px + py * py
                if d2 < best {
                    best = d2
                    bestT = (Double(s) + u) / Double(n)
                    bestHalf = a.halfWidth + (b.halfWidth - a.halfWidth) * u
                    let l = ab2.squareRoot()
                    tx = abx / l
                    ty = aby / l
                }
            }
            return (best.squareRoot(), bestHalf, tx, ty, bestT)
        }

        // --- Lakes: on land, away from the river, the edges and each other
        let lakeCount = max(2, Int((w * h / 8_000_000).rounded()))
        var attempts = 0
        while lakes.count < lakeCount && attempts < 2000 {
            attempts += 1
            let r = short * (0.04 + rng.next() * 0.04)
            let x = r * 1.6 + rng.next() * (w - r * 3.2)
            let y = r * 1.6 + rng.next() * (h - r * 3.2)
            let rv = nearest(river, x, y)
            guard rv.d - rv.half > r * 1.6 + 250 else { continue }
            guard lakes.allSatisfy({ ($0.x - x) * ($0.x - x) + ($0.y - y) * ($0.y - y) > pow($0.radius + r + 500, 2) }) else { continue }
            lakes.append(Lake(x: x, y: y, radius: r))
        }

        // --- Streams: each lake → nearest of (river, lakes already joined); closest to the river first
        let streamHalf = max(26, min(48, short * 0.009))
        let order = lakes.indices.sorted { nearest(river, lakes[$0].x, lakes[$0].y).d < nearest(river, lakes[$1].x, lakes[$1].y).d }
        var joined: [Int] = []
        let bend = ValueNoise(seed: seed &+ 53, scale: 0.4, octaves: 2)
        for (k, li) in order.enumerated() {
            let lake = lakes[li]
            // Target: closest river centre point or joined lake centre
            var target = (x: 0.0, y: 0.0), bestD = Double.infinity
            for p in river {
                let d = (p.x - lake.x) * (p.x - lake.x) + (p.y - lake.y) * (p.y - lake.y)
                if d < bestD { bestD = d; target = (p.x, p.y) }
            }
            for j in joined {
                let o = lakes[j]
                let d = (o.x - lake.x) * (o.x - lake.x) + (o.y - lake.y) * (o.y - lake.y)
                if d < bestD { bestD = d; target = (o.x, o.y) }
            }
            joined.append(li)
            let sx = target.x - lake.x, sy = target.y - lake.y
            let sl = (sx * sx + sy * sy).squareRoot()
            let px = -sy / sl, py = sx / sl
            var line: [RiverPoint] = []
            let n = 30
            for i in 0 ... n {
                let t = Double(i) / Double(n)
                // Wiggle, pinned at both ends
                let off = (bend(t * 3, Double(k) * 7.3) - 0.5) * 2 * min(sl * 0.18, 260) * sin(t * .pi)
                line.append(RiverPoint(x: lake.x + sx * t + px * off, y: lake.y + sy * t + py * off, halfWidth: streamHalf))
            }
            streams.append(line) // source (lake) → mouth: the current flows out of the lake
        }

        let elevation = ValueNoise(seed: seed &+ 23, scale: short * 0.45, octaves: 3)
        let wobble = ValueNoise(seed: seed &+ 37, scale: short * 0.12, octaves: 3)
        let shore = ValueNoise(seed: seed &+ 61, scale: short * 0.04, octaves: 2)
        let moistureRange = short * 0.2
        let n = cols * rows
        var moistureOf = [Double](repeating: 0, count: n)
        var heightOf = [Double](repeating: -.infinity, count: n)
        var land: [Int] = []
        land.reserveCapacity(n)
        let cell = Double(MAP_CELL)

        for cy in 0 ..< rows {
            for cx in 0 ..< cols {
                let x = (Double(cx) + 0.5) * cell
                let y = (Double(cy) + 0.5) * cell
                let i = cy * cols + cx

                // River: deep channel with current, still shallows along the banks
                let rv = nearest(river, x, y)
                if rv.d < rv.half {
                    let deep = rv.d < rv.half * 0.6
                    biome[i] = deep ? Biome.deep : Biome.shallow
                    if deep {
                        let strength = 0.035 * (1 - (rv.d / rv.half) * (rv.d / rv.half))
                        flowX[i] = Float(rv.tx * strength)
                        flowY[i] = Float(rv.ty * strength)
                    }
                    continue
                }
                var fromWater = rv.d - rv.half

                // Streams: a narrow deep core with a gentle current towards the mouth
                var inWater = false
                for line in streams {
                    let st = nearest(line, x, y)
                    if st.d < st.half {
                        let deep = st.d < st.half * 0.45
                        biome[i] = deep ? Biome.deep : Biome.shallow
                        if deep {
                            let strength = 0.015 * (1 - (st.d / st.half) * (st.d / st.half))
                            flowX[i] = Float(st.tx * strength)
                            flowY[i] = Float(st.ty * strength)
                        }
                        inWater = true
                        break
                    }
                    fromWater = min(fromWater, st.d - st.half)
                }
                if inWater { continue }

                // Lakes: still water, ragged shore
                for lake in lakes {
                    let d = ((x - lake.x) * (x - lake.x) + (y - lake.y) * (y - lake.y)).squareRoot()
                    let r = lake.radius * (0.8 + 0.4 * shore(x, y))
                    if d < r {
                        biome[i] = d < r * 0.62 ? Biome.deep : Biome.shallow
                        inWater = true
                        break
                    }
                    fromWater = min(fromWater, d - r)
                }
                if inWater { continue }

                // Wetter near water and downstream (swamp/delta near the mouth)
                moistureOf[i] = exp(-fromWater / moistureRange) + (wobble(x, y) - 0.5) * 0.35 + 0.12 * rv.t
                // High ground near the source; never right on the bank
                let fromSource = ((x - start.x) * (x - start.x) + (y - start.y) * (y - start.y)).squareRoot() / diag
                if fromWater > 30 { heightOf[i] = elevation(x, y) + 0.3 * (1 - fromSource) }
                land.append(i)
            }
        }

        // Classify by QUANTILES so every seed/world size gets similar shares; only the shapes differ
        let rocksShare = 0.11
        let byHeight = land.sorted { heightOf[$0] > heightOf[$1] }
        let rockCount = Int(Double(land.count) * rocksShare)
        var isRock = [Bool](repeating: false, count: n)
        for k in 0 ..< rockCount { isRock[byHeight[k]] = true }

        let rest = land.filter { !isRock[$0] }.sorted { moistureOf[$0] > moistureOf[$1] }
        // Wettest → driest
        let shares: [(UInt8, Double)] = [(Biome.swamp, 0.17), (Biome.forest, 0.33), (Biome.meadow, 0.36), (Biome.desert, 0.14)]
        var k = 0
        for (b, share) in shares {
            let count = b == Biome.desert ? rest.count - k : Int(Double(rest.count) * share)
            var c = 0
            while c < count, k < rest.count {
                biome[rest[k]] = b
                k += 1
                c += 1
            }
        }
        for i in 0 ..< n where isRock[i] { biome[i] = Biome.rocks }
    }
}

/// Unretained read-only view of the map for hot loops.
struct MapView {
    let biome: UnsafeMutablePointer<UInt8>
    let flowX, flowY: UnsafeMutablePointer<Float>
    let cols, rows: Int
    let invCell: Float

    init(_ m: BiomeMap) {
        biome = m.biome.base; flowX = m.flowX.base; flowY = m.flowY.base
        cols = m.cols; rows = m.rows; invCell = 1 / MAP_CELL
    }

    @inline(__always) func cellIndex(_ x: Float, _ y: Float) -> Int {
        var cx = Int((x * invCell).rounded(.down))
        var cy = Int((y * invCell).rounded(.down))
        if cx < 0 { cx = 0 } else if cx >= cols { cx = cols - 1 }
        if cy < 0 { cy = 0 } else if cy >= rows { cy = rows - 1 }
        return cy * cols + cx
    }
}
