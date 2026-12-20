import Synchronization

/// Arcade physics on top of two grids. Knows creatures, food and features only as circles.
/// - static grid: features (trunks, boulders, reeds), built once
/// - creature grid: rebuilt every tick (counting sort, cheap)
/// - food grid: rebuilt every `foodGridEvery` ticks — food barely moves, and there's a lot of it.
///   Eaten pellets disappear at once (rays/collisions check `alive`); new ones become visible
///   at the next rebuild (≤ a few ticks).
/// The world border acts as four walls just outside [0, width] × [0, height].
///
/// Thread safety: `raycast` and `isBlocked` only READ the grids, so the parallel think phase can
/// call them freely. `rebuildDynamic` and `resolve` mutate state and run serially.
public final class Physics {
    public static let cellSize: Float = 64
    /// Creatures bounce a little off each other and off obstacles.
    static let bounce: Float = 0.2

    public let width: Float
    public let height: Float
    public let features: [Feature]
    let staticGrid: CellGrid
    let dynamicGrid: CellGrid
    let foodGrid: CellGrid
    /// Ticks between food grid rebuilds.
    public static let foodGridEvery = 4
    private unowned(unsafe) let creatures: Creatures
    private unowned(unsafe) let food: FoodPool

    init(width: Float, height: Float, features: [Feature], creatures: Creatures, food: FoodPool) {
        self.width = width
        self.height = height
        self.features = features
        self.creatures = creatures
        self.food = food
        staticGrid = CellGrid(width: width, height: height, cellSize: Physics.cellSize)
        dynamicGrid = CellGrid(width: width, height: height, cellSize: Physics.cellSize)
        foodGrid = CellGrid(width: width, height: height, cellSize: Physics.cellSize)
        staticGrid.clear()
        for (k, f) in features.enumerated() {
            staticGrid.add(GridItem(x: f.x, y: f.y, r: f.radius, id: Int32(k),
                                    kind: f.kind.isSolid ? ItemKind.obstacle : ItemKind.reed))
        }
        staticGrid.build()
        rebuildDynamic()
        rebuildFood()
    }

    /// Snapshot of where creatures are right now. Once per tick, before they move: rays read it, and
    /// collisions use it as a broad phase (with a margin for this tick's movement).
    func rebuildDynamic() {
        let g = dynamicGrid
        g.clear()
        let c = creatures.refs()
        g.addAll(creatures.count) { n, out in
            for i in 0 ..< n {
                out[i] = GridItem(x: c.posX[i], y: c.posY[i], r: c.radius[i], id: Int32(i), kind: ItemKind.creature)
            }
            return n
        }
        g.build()
    }

    /// Snapshot of the live food. Afterwards released food slots may be reused.
    func rebuildFood() {
        let g = foodGrid
        g.clear()
        let f = food
        let fx = f.x.base, fy = f.y.base, fr = f.radius.base, alive = f.alive.base
        g.addAll(f.slots) { n, out in
            var w = 0
            for i in 0 ..< n where alive[i] {
                out[w] = GridItem(x: fx[i], y: fy[i], r: fr[i], id: Int32(i), kind: ItemKind.food)
                w += 1
            }
            return w
        }
        g.build()
        f.recycle()
    }

    // MARK: - Rays

    /// Closest hit along a ray from (ox, oy) in the normalized direction (dx, dy), up to `maxDistance`.
    /// Ignores the creature in slot `ignore`. Returns the distance and the kind (`none` = nothing hit).
    /// Walks only the cells the ray passes through (DDA) and stops at the first cell that can't
    /// contain a closer hit. Duplicates (an item in several cells) are harmless: same distance.
    public static let none: UInt8 = 255

    public func raycast(_ ox: Float, _ oy: Float, _ dx: Float, _ dy: Float, _ maxDistance: Float, ignore: Int32) -> (distance: Float, kind: UInt8) {
        RayCaster(self).cast(ox, oy, dx, dy, maxDistance, ignore: ignore)
    }

    var foodAliveBase: UnsafeMutablePointer<Bool> { food.alive.base }

    /// Unretained grid pointers for the parallel phase (take once per chunk).
    func rayCaster() -> RayCaster { RayCaster(self) }

    /// Distance along the ray to a circle, -1 if missed within maxDistance, 0 if the origin is inside.
    @inline(__always)
    static func rayCircle(_ px: Float, _ py: Float, _ r: Float, _ ox: Float, _ oy: Float, _ dx: Float, _ dy: Float, _ maxDistance: Float) -> Float {
        // Solve |o + t·d − p|² = r²
        let lx = ox - px
        let ly = oy - py
        let b = lx * dx + ly * dy
        let c = lx * lx + ly * ly - r * r
        if c <= 0 { return 0 }
        let disc = b * b - c
        if disc < 0 { return -1 }
        let t = -b - disc.squareRoot()
        return t >= 0 && t <= maxDistance ? t : -1
    }

    // MARK: - Queries

    /// True if a circle at (x, y) would overlap a wall, a solid feature or a creature.
    public func isBlocked(radius r: Float, _ x: Float, _ y: Float) -> Bool {
        if x - r < 0 || y - r < 0 || x + r > width || y + r > height { return true }
        let x0 = staticGrid.cellX(x - r), x1 = staticGrid.cellX(x + r)
        let y0 = staticGrid.cellY(y - r), y1 = staticGrid.cellY(y + r)
        let c = creatures
        for cy in y0 ... y1 {
            for cx in x0 ... x1 {
                let cell = cy * staticGrid.cols + cx
                for k in Int(staticGrid.start[cell]) ..< Int(staticGrid.start[cell + 1]) {
                    let it = staticGrid.items[k]
                    if it.kind == ItemKind.obstacle && overlaps(x, y, r, it.x, it.y, it.r) { return true }
                }
                for k in Int(dynamicGrid.start[cell]) ..< Int(dynamicGrid.start[cell + 1]) {
                    let it = dynamicGrid.items[k]
                    guard it.kind == ItemKind.creature, Int(it.id) < c.count else { continue }
                    let j = Int(it.id)
                    if overlaps(x, y, r, c.posX[j], c.posY[j], c.radius[j]) { return true }
                }
            }
        }
        return false
    }

    @inline(__always) private func overlaps(_ ax: Float, _ ay: Float, _ ar: Float, _ bx: Float, _ by: Float, _ br: Float) -> Bool {
        let dx = ax - bx, dy = ay - by, rr = ar + br
        return dx * dx + dy * dy < rr * rr
    }

    // MARK: - Collisions

    // Scratch for the parallel resolve: new position/velocity per creature slot
    private let newX = Column<Float>(capacity: 1024, fill: 0)
    private let newY = Column<Float>(capacity: 1024, fill: 0)
    private let newVX = Column<Float>(capacity: 1024, fill: 0)
    private let newVY = Column<Float>(capacity: 1024, fill: 0)
    private let eatenCounter = Atomic<Int>(0)

    /// Pushes overlapping bodies apart (by inverse mass) and lets creatures eat the food they touch.
    ///
    /// PARALLEL over creatures. Each creature computes only its OWN correction from the positions at
    /// the start of the phase (read the columns, write scratch, copy back) — so the result doesn't
    /// depend on thread order: a pair is seen from both sides and each side takes its share of the
    /// push and impulse. Then solid obstacles and walls fix the creature's own position (they win
    /// over creature pushes). Food: whoever flips the pellet's `alive` flag first (atomic) eats it —
    /// with two creatures touching one pellet in the same tick the winner depends on thread timing.
    /// Returns the number of pellets eaten.
    func resolve() -> Int {
        let count = creatures.count
        guard count > 0 else { return 0 }
        for col in [newX, newY, newVX, newVY] where col.capacity < count { col.reserve(count) }
        let c = creatures.refs()
        let nx = newX.base, ny = newY.base, nvx = newVX.base, nvy = newVY.base
        let fx = food.x.base, fy = food.y.base, fr = food.radius.base, fe = food.energy.base
        food.reserveEatenList()
        let eatenList = food.eatenList.base
        let pool = food
        // The alive flags are claimed atomically (Atomic<Bool> has Bool's layout)
        let fAlive = UnsafeMutableRawPointer(food.alive.base).assumingMemoryBound(to: Atomic<Bool>.self)
        let eaten = creatures.eaten.base
        let sg = staticGrid, dg = dynamicGrid
        let sStart = sg.start.base, sItems = sg.items.base
        let dStart = dg.start.base, dItems = dg.items.base
        let fStart = foodGrid.start.base, fItems = foodGrid.items.base
        let cols = sg.cols, maxX = sg.cols - 1, maxY = sg.rows - 1, inv = sg.invCell
        let e = Physics.bounce
        let width = self.width, height = self.height
        // The grid was built before this tick's movement: widen the query by how far two bodies
        // could have moved since (top speed + river drift, both sides)
        let margin = 2 * (LOCOMOTION.maxSpeedCap + 0.035 * ECOLOGY.driftSpeed) + 1
        eatenCounter.store(0, ordering: .relaxed)
        @inline(__always) func cell(_ v: Float, _ max: Int) -> Int {
            let k = Int((v * inv).rounded(.down))
            return k < 0 ? 0 : k > max ? max : k
        }

        Parallel.forEach(count) { range in
            var eatenHere = 0
            for i in range {
                let r = c.radius[i]
                let invA = 1 / c.mass[i]
                let ox = c.posX[i], oy = c.posY[i], ovx = c.velX[i], ovy = c.velY[i]
                var px = ox, py = oy, vx = ovx, vy = ovy
                let x0 = cell(ox - r - margin, maxX), x1 = cell(ox + r + margin, maxX)
                let y0 = cell(oy - r - margin, maxY), y1 = cell(oy + r + margin, maxY)

                // 1. Other creatures (start-of-phase positions, my share only)
                for cy in y0 ... y1 {
                    for cx in x0 ... x1 {
                        let k0 = cy * cols + cx
                        for k in Int(dStart[k0]) ..< Int(dStart[k0 + 1]) {
                            let j = Int(dItems[k].id)
                            guard j != i else { continue }
                            // An item spanning several cells is met once per cell: count it only in
                            // the first cell of the query box it covers
                            let it = dItems[k]
                            if cell(it.x - it.r, maxX) < x0 ? cx != x0 : cx != cell(it.x - it.r, maxX) { continue }
                            if cell(it.y - it.r, maxY) < y0 ? cy != y0 : cy != cell(it.y - it.r, maxY) { continue }
                            var dx = ox - c.posX[j], dy = oy - c.posY[j]
                            let rr = r + c.radius[j]
                            let d2 = dx * dx + dy * dy
                            guard d2 < rr * rr else { continue }
                            let d = d2.squareRoot()
                            if d > 0 { dx /= d; dy /= d } else if i < j { dx = 1; dy = 0 } else { dx = -1; dy = 0 }
                            let invB = 1 / c.mass[j]
                            let total = invA + invB
                            let push = (rr - d) * invA / total
                            px += dx * push
                            py += dy * push
                            let vn = (ovx - c.velX[j]) * dx + (ovy - c.velY[j]) * dy
                            if vn < 0 {
                                let jImp = -(1 + e) * vn / total
                                vx += dx * jImp * invA
                                vy += dy * jImp * invA
                            }
                        }
                    }
                }

                // 2. Solid obstacles: only the creature moves
                for cy in y0 ... y1 {
                    for cx in x0 ... x1 {
                        let k0 = cy * cols + cx
                        for k in Int(sStart[k0]) ..< Int(sStart[k0 + 1]) {
                            let it = sItems[k]
                            guard it.kind == ItemKind.obstacle else { continue }
                            var dx = px - it.x, dy = py - it.y
                            let rr = r + it.r
                            let d2 = dx * dx + dy * dy
                            guard d2 < rr * rr else { continue }
                            let d = d2.squareRoot()
                            if d > 0 { dx /= d; dy /= d } else { dx = 1; dy = 0 }
                            px += dx * (rr - d)
                            py += dy * (rr - d)
                            let vn = vx * dx + vy * dy
                            if vn < 0 {
                                vx -= (1 + e) * vn * dx
                                vy -= (1 + e) * vn * dy
                            }
                        }
                    }
                }

                // 3. World border
                if px < r { px = r; if vx < 0 { vx *= -e } }
                if px > width - r { px = width - r; if vx > 0 { vx *= -e } }
                if py < r { py = r; if vy < 0 { vy *= -e } }
                if py > height - r { py = height - r; if vy > 0 { vy *= -e } }

                // 4. Food touched at the final position: claim it atomically
                if c.alive[i] {
                    let fx0 = cell(px - r, maxX), fx1 = cell(px + r, maxX)
                    let fy0 = cell(py - r, maxY), fy1 = cell(py + r, maxY)
                    var energy = c.energy[i]
                    let maxEnergy = c.maxEnergy[i]
                    for cy in fy0 ... fy1 {
                        for cx in fx0 ... fx1 {
                            let k0 = cy * cols + cx
                            for k in Int(fStart[k0]) ..< Int(fStart[k0 + 1]) {
                                let j = Int(fItems[k].id)
                                let dx = px - fx[j], dy = py - fy[j]
                                let rr = r + fr[j]
                                guard dx * dx + dy * dy < rr * rr else { continue }
                                guard (fAlive + j).pointee.compareExchange(expected: true, desired: false, ordering: .relaxed).exchanged
                                else { continue }
                                eatenList[pool.eatenCount.wrappingAdd(1, ordering: .relaxed).oldValue] = Int32(j)
                                energy = min(energy + fe[j], maxEnergy)
                                eaten[i] += 1
                                eatenHere += 1
                            }
                        }
                    }
                    c.energy[i] = energy
                }

                nx[i] = px; ny[i] = py; nvx[i] = vx; nvy[i] = vy
            }
            if eatenHere > 0 { self.eatenCounter.add(eatenHere, ordering: .relaxed) } // once per chunk
        }

        c.posX.update(from: nx, count: count)
        c.posY.update(from: ny, count: count)
        c.velX.update(from: nvx, count: count)
        c.velY.update(from: nvy, count: count)
        return eatenCounter.load(ordering: .relaxed)
    }
}

/// Read-only ray caster over raw grid pointers (no retain/release per ray). See `Physics.raycast`.
struct RayCaster {
    let sStart, dStart, fStart: UnsafeMutablePointer<Int32>
    let sItems, dItems, fItems: UnsafeMutablePointer<GridItem>
    let foodAlive: UnsafeMutablePointer<Bool>
    let cols, rows: Int
    let size, invCell, width, height: Float

    init(_ p: Physics) {
        sStart = p.staticGrid.start.base; sItems = p.staticGrid.items.base
        dStart = p.dynamicGrid.start.base; dItems = p.dynamicGrid.items.base
        fStart = p.foodGrid.start.base; fItems = p.foodGrid.items.base
        foodAlive = p.foodAliveBase
        cols = p.staticGrid.cols; rows = p.staticGrid.rows
        size = p.staticGrid.cellSize; invCell = p.staticGrid.invCell
        width = p.width; height = p.height
    }

    @inline(__always)
    func cast(_ ox: Float, _ oy: Float, _ dx: Float, _ dy: Float, _ maxDistance: Float, ignore: Int32) -> (distance: Float, kind: UInt8) {
        var bestT = maxDistance
        var bestKind = Physics.none

        // World border (walls just outside it)
        let tx: Float = dx > 0 ? (width - ox) / dx : dx < 0 ? -ox / dx : .infinity
        let ty: Float = dy > 0 ? (height - oy) / dy : dy < 0 ? -oy / dy : .infinity
        let tWall = max(0, min(tx, ty))
        if tWall < bestT {
            bestT = tWall
            bestKind = ItemKind.obstacle
        }

        var cx = Int((ox * invCell).rounded(.down))
        var cy = Int((oy * invCell).rounded(.down))
        cx = cx < 0 ? 0 : cx >= cols ? cols - 1 : cx
        cy = cy < 0 ? 0 : cy >= rows ? rows - 1 : cy
        let stepX = dx > 0 ? 1 : -1
        let stepY = dy > 0 ? 1 : -1
        // Distance along the ray to the next vertical / horizontal cell border
        var tMaxX: Float = dx != 0 ? (Float(cx + (dx > 0 ? 1 : 0)) * size - ox) / dx : .infinity
        var tMaxY: Float = dy != 0 ? (Float(cy + (dy > 0 ? 1 : 0)) * size - oy) / dy : .infinity
        let tDeltaX: Float = dx != 0 ? size / abs(dx) : .infinity
        let tDeltaY: Float = dy != 0 ? size / abs(dy) : .infinity

        while true {
            let cell = cy * cols + cx
            var k = Int(sStart[cell])
            var end = Int(sStart[cell + 1])
            while k < end {
                let it = sItems[k]
                k += 1
                let t = Physics.rayCircle(it.x, it.y, it.r, ox, oy, dx, dy, bestT)
                if t >= 0 && t < bestT {
                    bestT = t
                    bestKind = it.kind
                }
            }
            k = Int(dStart[cell])
            end = Int(dStart[cell + 1])
            while k < end {
                let it = dItems[k]
                k += 1
                if it.id == ignore { continue }
                let t = Physics.rayCircle(it.x, it.y, it.r, ox, oy, dx, dy, bestT)
                if t >= 0 && t < bestT {
                    bestT = t
                    bestKind = ItemKind.creature
                }
            }
            k = Int(fStart[cell])
            end = Int(fStart[cell + 1])
            while k < end {
                let it = fItems[k]
                k += 1
                if !foodAlive[Int(it.id)] { continue } // eaten since the last food-grid rebuild
                let t = Physics.rayCircle(it.x, it.y, it.r, ox, oy, dx, dy, bestT)
                if t >= 0 && t < bestT {
                    bestT = t
                    bestKind = ItemKind.food
                }
            }

            // Nothing in later cells can be closer than a hit inside this one
            let tExit = tMaxX < tMaxY ? tMaxX : tMaxY
            if tExit >= bestT { break }
            if tMaxX < tMaxY {
                cx += stepX
                tMaxX += tDeltaX
                if cx < 0 || cx >= cols { break }
            } else {
                cy += stepY
                tMaxY += tDeltaY
                if cy < 0 || cy >= rows { break }
            }
        }
        return (bestT, bestKind)
    }
}
