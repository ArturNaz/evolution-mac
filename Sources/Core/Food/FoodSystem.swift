import Foundation

/// How each biome produces food. Rates are tuned so that every biome yields roughly the same
/// energy per area, EXCEPT the desert (deliberately poor).
public enum ECOLOGY {
    /// Meadow: grass regrows on a fixed spot this many ticks after being eaten.
    public static let grassRegrow: Float = 300
    /// Rocks: moss at the foot of boulders.
    public static let mossRegrow: Float = 350
    /// River shallows: algae on the bed.
    public static let algaeRegrow: Float = 350
    /// Forest: each fruiting tree drops a fruit every N ticks, up to `treeCap` around it.
    public static let treeInterval: Float = 160
    public static let treeCap = 3
    public static let treeDropRadius: Float = 22
    /// Desert oases: rich but rare.
    public static let oasisInterval: Float = 45
    public static let oasisCap = 8
    public static let oasisDropRadius: Float = 40
    /// Swamp: insects per tick per 100 000 px² of swamp; each lives only a while.
    public static let insectRate: Float = 0.3
    public static let insectLife: (min: Float, max: Float) = (300, 900)
    /// River: plankton per tick per 100 000 px² of water, released upstream, drifts down.
    public static let planktonRate: Float = 0.08
    public static let planktonLife = 900
    /// Drifting food is moved every N ticks (by N steps).
    public static let driftEvery = 3
    /// Drift speed (px/tick) per unit of map flow.
    public static let driftSpeed: Float = 30
}

/// Keeps the world supplied with food, differently in every biome:
/// - meadow: grass regrows on fixed spots      → grazing, moving on
/// - forest: trees drop fruit around them      → stay near "your" tree
/// - swamp:  insects pop up anywhere, briefly  → sit and wait (ambush)
/// - river:  plankton drifts with the current  → catch it downstream / in still water
/// - desert: rare oases drop rich food         → travel between oases
/// - rocks:  moss regrows at the foot of rocks → follow the walls, squeeze into gaps
public final class FoodSystem {
    private struct Spot {
        var x: Float, y: Float
        var food: Int32 = -1
        var regrowAt: Int = 0
    }

    private struct Source {
        var x: Float, y: Float
        var live = 0
        var nextAt: Float
    }

    /// Global food multiplier (1 = default). The main knob of the ecosystem.
    public var abundance: Float = 1
    /// Pellets eaten since start (for metrics).
    public private(set) var eatenTotal = 0

    public unowned(unsafe) let pool: FoodPool
    private unowned(unsafe) let map: BiomeMap
    private unowned(unsafe) let random: Random
    /// Set after construction (physics needs the pool first).
    unowned(unsafe) var physics: Physics!

    private var tick = 0
    private var live = IndexedSet()
    /// Pellets carried by the current (subset of live).
    private var drifters = IndexedSet()
    /// Expiry times of short-lived pellets (ids = food slots).
    private var expiry = TimerWheel()
    /// Regrow times of empty spots (ids = spotCode).
    private var regrow = TimerWheel()
    private var grass: [Spot]
    private var moss: [Spot]
    private var algae: [Spot]
    private var trees: [Source]
    private var oases: [Source]
    private let swampArea: Float
    private let waterArea: Float
    /// Share of the deep water that is still (lakes), for placing plankton.
    private let lakeWaterShare: Float
    private var insectBudget: Float = 0
    private var planktonBudget: Float = 0

    init(pool: FoodPool, map: BiomeMap, sites: FoodSites, random: Random) {
        self.pool = pool
        self.map = map
        self.random = random
        let spot = { (p: SIMD2<Float>) in Spot(x: p.x, y: p.y) }
        // Random start phase per source, so trees/oases don't all drop food on the same tick
        grass = sites.grass.map(spot)
        moss = sites.moss.map(spot)
        algae = sites.algae.map(spot)
        trees = sites.trees.map { Source(x: $0.x, y: $0.y, nextAt: random.float() * ECOLOGY.treeInterval) }
        oases = sites.oases.map { Source(x: $0.x, y: $0.y, nextAt: random.float() * ECOLOGY.oasisInterval) }
        let coverage = map.coverage()
        let area = map.width * map.height
        swampArea = coverage[Int(Biome.swamp)] * area
        waterArea = (coverage[Int(Biome.shallow)] + coverage[Int(Biome.deep)]) * area
        var deep = 0, still = 0
        for i in 0 ..< map.cols * map.rows where map.biome[i] == Biome.deep {
            deep += 1
            if map.flowX[i] == 0 && map.flowY[i] == 0 { still += 1 }
        }
        lakeWaterShare = deep > 0 ? Float(still) / Float(deep) : 0
    }

    public var count: Int { live.count }

    /// Fills the world as if it had been running for a while.
    func populate() {
        for s in grass.indices { growOn(&grass[s], s, .grass, .grass) }
        for s in moss.indices { growOn(&moss[s], s, .moss, .moss) }
        for s in algae.indices { growOn(&algae[s], s, .algae, .algae) }
        for t in trees.indices { for _ in 0 ..< ECOLOGY.treeCap - 1 { dropAround(t, tree: true) } }
        for o in oases.indices { for _ in 0 ..< ECOLOGY.oasisCap / 2 { dropAround(o, tree: false) } }
        for _ in 0 ..< 300 { spawnStreams() } // insects + plankton reach a steady state
        for _ in 0 ..< 400 / ECOLOGY.driftEvery { driftAll(ECOLOGY.driftEvery) }
    }

    func update() {
        tick += 1
        collectDead()
        if tick % ECOLOGY.driftEvery == 0 { driftAll(ECOLOGY.driftEvery) }

        for code in regrow.take(tick) {
            let (kind, s) = (code >> 28, Int(code & 0x0FFF_FFFF))
            guard abundance > 0 else { regrow.schedule(code, at: tick + 60, now: tick); continue }
            switch kind {
            case 0: if grass[s].food < 0 { growOn(&grass[s], s, .grass, .grass) }
            case 1: if moss[s].food < 0 { growOn(&moss[s], s, .moss, .moss) }
            default: if algae[s].food < 0 { growOn(&algae[s], s, .algae, .algae) }
            }
        }
        guard abundance > 0 else { return }
        let now = Float(tick)
        for t in trees.indices where now >= trees[t].nextAt {
            trees[t].nextAt = now + jitter(ECOLOGY.treeInterval / abundance, 0.3)
            if trees[t].live < ECOLOGY.treeCap { dropAround(t, tree: true) }
        }
        for o in oases.indices where now >= oases[o].nextAt {
            oases[o].nextAt = now + jitter(ECOLOGY.oasisInterval / abundance, 0.3)
            if oases[o].live < ECOLOGY.oasisCap { dropAround(o, tree: false) }
        }
        spawnStreams()
    }

    /// Timer id of a spot: kind in the top bits (0 grass, 1 moss, 2 algae), index below.
    @inline(__always) private static func spotCode(_ kind: UInt32, _ index: Int) -> UInt32 { kind << 28 | UInt32(index) }

    /// Handles only the pellets that died since the last tick: the ones eaten (collision phase
    /// lists them) and the ones whose time ran out (timer wheel). No scan over all food.
    private func collectDead() {
        let p = pool
        let n = p.eatenCount.load(ordering: .relaxed)
        for k in 0 ..< n {
            eatenTotal += 1
            kill(Int(p.eatenList[k]))
        }
        p.eatenCount.store(0, ordering: .relaxed)
        for id in expiry.take(tick) {
            let i = Int(id)
            // The slot may have died and been reused since: check it's still the same pellet's time
            guard p.alive[i], p.expiresAt[i] >= 0, p.expiresAt[i] <= tick else { continue }
            p.alive[i] = false
            kill(i)
        }
    }

    /// Bookkeeping for a dead pellet (`alive` already false), then frees the slot.
    private func kill(_ i: Int) {
        let p = pool
        let origin = FoodOrigin(rawValue: p.originKind[i]) ?? .none
        let o = Int(p.originIndex[i])
        // ±40%: a patch grazed bare at once doesn't regrow all on the same tick
        let regrowAt = { (base: Float) in self.tick + Int(self.jitter(base / max(0.05, self.abundance), 0.4)) }
        switch origin {
        case .grass:
            grass[o].food = -1; grass[o].regrowAt = regrowAt(ECOLOGY.grassRegrow)
            regrow.schedule(Self.spotCode(0, o), at: grass[o].regrowAt, now: tick)
        case .moss:
            moss[o].food = -1; moss[o].regrowAt = regrowAt(ECOLOGY.mossRegrow)
            regrow.schedule(Self.spotCode(1, o), at: moss[o].regrowAt, now: tick)
        case .algae:
            algae[o].food = -1; algae[o].regrowAt = regrowAt(ECOLOGY.algaeRegrow)
            regrow.schedule(Self.spotCode(2, o), at: algae[o].regrowAt, now: tick)
        case .tree: trees[o].live -= 1
        case .oasis: oases[o].live -= 1
        case .none: break
        }
        live.remove(i)
        drifters.remove(i)
        p.release(i)
    }

    private func setExpiry(_ f: Int, at: Int) {
        pool.expiresAt[f] = at
        expiry.schedule(UInt32(f), at: at, now: tick)
    }

    private func setDrifting(_ f: Int) {
        pool.drifting[f] = true
        drifters.insert(f)
    }

    /// Insects (swamp) and plankton (river): continuous streams scaled by area.
    private func spawnStreams() {
        insectBudget += ECOLOGY.insectRate * abundance * swampArea / 100_000
        while insectBudget >= 1 {
            insectBudget -= 1
            guard let pt = map.randomPoint(in: Biome.swamp, { self.random.double() }) else { continue }
            let f = spawn(pt.x, pt.y, .insect)
            setExpiry(f, at: tick + Int(random.range(ECOLOGY.insectLife.min, ECOLOGY.insectLife.max)))
        }

        planktonBudget += ECOLOGY.planktonRate * abundance * waterArea / 100_000
        let river = map.river
        while planktonBudget >= 1 {
            planktonBudget -= 1
            // In proportion to area: lake/stream water gets its share where it is (still water, it
            // stays); the river's share is released in its upper third and drifts down
            var x: Float, y: Float
            if random.float() < lakeWaterShare, let p = map.randomPoint(in: Biome.deep, attempts: 20, { self.random.double() }),
               map.flowX[map.cellIndex(p.x, p.y)] == 0 && map.flowY[map.cellIndex(p.x, p.y)] == 0 {
                x = p.x; y = p.y
            } else {
                let r = river[Int(random.float() * Float(river.count) * 0.35)]
                let a = random.float() * 2 * .pi
                let d = random.float() * Float(r.halfWidth) * 0.8
                x = Float(r.x) + cos(a) * d
                y = Float(r.y) + sin(a) * d
            }
            if x < 0 || y < 0 || x >= map.width || y >= map.height { continue }
            let f = spawn(x, y, .plankton)
            setDrifting(f)
            setExpiry(f, at: tick + ECOLOGY.planktonLife)
        }
    }

    /// Moves drifting pellets with the current; they settle where the water is still.
    private func driftAll(_ steps: Int) {
        let p = pool
        let k = ECOLOGY.driftSpeed * Float(steps)
        let still = 0.01 * Float(steps * steps)
        // Backwards: removing swaps the last (already visited) element into the current position
        var idx = drifters.count - 1
        while idx >= 0 {
            let i = Int(drifters.items[idx])
            idx -= 1
            let cell = map.cellIndex(p.x[i], p.y[i])
            let fx = map.flowX[cell] * k
            let fy = map.flowY[cell] * k
            if fx * fx + fy * fy < still {
                p.drifting[i] = false // settled in still water / on the bank
                drifters.remove(i)
                continue
            }
            let x = p.x[i] + fx
            let y = p.y[i] + fy
            if x < 0 || y < 0 || x >= map.width || y >= map.height {
                p.alive[i] = false // carried out of the world
                kill(i)
                continue
            }
            p.x[i] = x
            p.y[i] = y
        }
    }

    private func growOn(_ spot: inout Spot, _ index: Int, _ kind: FoodKind, _ origin: FoodOrigin) {
        let f = spawn(spot.x, spot.y, kind)
        pool.originKind[f] = origin.rawValue
        pool.originIndex[f] = Int32(index)
        spot.food = Int32(f)
    }

    private func dropAround(_ index: Int, tree: Bool) {
        let s = tree ? trees[index] : oases[index]
        let kind: FoodKind = tree ? .fruit : .date
        let radius = tree ? ECOLOGY.treeDropRadius : ECOLOGY.oasisDropRadius
        for _ in 0 ..< 6 {
            let a = random.float() * 2 * .pi
            let d = 6 + random.float() * radius
            let x = s.x + cos(a) * d, y = s.y + sin(a) * d
            if physics.isBlocked(radius: kind.radius, x, y) { continue }
            let f = spawn(x, y, kind)
            pool.originKind[f] = (tree ? FoodOrigin.tree : .oasis).rawValue
            pool.originIndex[f] = Int32(index)
            if tree { trees[index].live += 1 } else { oases[index].live += 1 }
            return
        }
    }

    private func spawn(_ x: Float, _ y: Float, _ kind: FoodKind) -> Int {
        let f = pool.spawn(x, y, kind)
        live.insert(f)
        return f
    }

    // MARK: - Save / load

    /// Live pellets for a save (positions, kind, where they grew, time left).
    func snapshot() -> [SavedFood] {
        let p = pool
        return live.items.compactMap { f in
            let i = Int(f)
            guard p.alive[i] else { return nil }
            return SavedFood(x: p.x[i], y: p.y[i], kind: p.kind[i],
                             expiresIn: p.expiresAt[i] >= 0 ? max(1, p.expiresAt[i] - tick) : -1,
                             drifting: p.drifting[i], origin: p.originKind[i], originIndex: p.originIndex[i])
        }
    }

    /// Puts saved pellets back instead of `populate()`. Empty spots get a random part of their regrow
    /// time, so they don't all sprout on the first tick.
    func restore(_ saved: [SavedFood]) {
        for s in saved {
            guard let kind = FoodKind(rawValue: s.kind) else { continue }
            let origin = FoodOrigin(rawValue: s.origin) ?? .none
            let o = Int(s.originIndex)
            // Only re-link to a site that exists and is free (the landscape is rebuilt from the seed)
            let linkable: Bool
            switch origin {
            case .grass: linkable = grass.indices.contains(o) && grass[o].food < 0
            case .moss: linkable = moss.indices.contains(o) && moss[o].food < 0
            case .algae: linkable = algae.indices.contains(o) && algae[o].food < 0
            case .tree: linkable = trees.indices.contains(o)
            case .oasis: linkable = oases.indices.contains(o)
            case .none: linkable = false
            }
            let f = spawn(s.x, s.y, kind)
            if s.expiresIn >= 0 { setExpiry(f, at: tick + s.expiresIn) }
            if s.drifting { setDrifting(f) }
            guard linkable else { continue }
            pool.originKind[f] = origin.rawValue
            pool.originIndex[f] = Int32(o)
            switch origin {
            case .grass: grass[o].food = Int32(f)
            case .moss: moss[o].food = Int32(f)
            case .algae: algae[o].food = Int32(f)
            case .tree: trees[o].live += 1
            case .oasis: oases[o].live += 1
            case .none: break
            }
        }
        let wait = { (base: Float) in Int(self.random.float() * base / max(0.05, self.abundance)) }
        for s in grass.indices where grass[s].food < 0 {
            grass[s].regrowAt = tick + wait(ECOLOGY.grassRegrow)
            regrow.schedule(Self.spotCode(0, s), at: grass[s].regrowAt, now: tick)
        }
        for s in moss.indices where moss[s].food < 0 {
            moss[s].regrowAt = tick + wait(ECOLOGY.mossRegrow)
            regrow.schedule(Self.spotCode(1, s), at: moss[s].regrowAt, now: tick)
        }
        for s in algae.indices where algae[s].food < 0 {
            algae[s].regrowAt = tick + wait(ECOLOGY.algaeRegrow)
            regrow.schedule(Self.spotCode(2, s), at: algae[s].regrowAt, now: tick)
        }
    }

    /// value × (1 ± spread), uniformly random — breaks up synchronised "waves" of food.
    private func jitter(_ value: Float, _ spread: Float) -> Float {
        value * (1 + (random.float() * 2 - 1) * spread)
    }
}
