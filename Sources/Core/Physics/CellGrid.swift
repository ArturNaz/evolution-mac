/// What a grid entry is. Rays classify hits by it; collisions pick what to resolve.
public enum ItemKind {
    public static let food: UInt8 = 0
    /// Solid static feature (trunk, boulder).
    public static let obstacle: UInt8 = 1
    public static let creature: UInt8 = 2
    /// Ray-only feature (reed): stops sight, bodies pass through.
    public static let reed: UInt8 = 3
}

/// Self-contained grid entry: rays and broad phase read position and size from the grid itself,
/// never from the live columns — so parallel phases can raycast while creatures move.
public struct GridItem: BitwiseCopyable {
    public var x: Float
    public var y: Float
    public var r: Float
    /// Slot in the owning store (creature slot, food slot, feature index).
    public var id: Int32
    public var kind: UInt8
}

/// Uniform grid over the (bounded) world in CSR form: one flat item array sorted by cell + a start
/// offset per cell. Rebuilt with a counting sort — O(items), no hashing, no per-cell arrays, and
/// queries walk contiguous memory. Items go into every cell their box covers.
public final class CellGrid {
    public let cellSize: Float
    public let invCell: Float
    public let cols: Int
    public let rows: Int
    /// start[c] ..< start[c + 1] = items of cell c.
    let start: Column<Int32>
    private(set) var items = Column<GridItem>(capacity: 1024, fill: GridItem(x: 0, y: 0, r: 0, id: 0, kind: 0))
    private let staged = Column<GridItem>(capacity: 1024, fill: GridItem(x: 0, y: 0, r: 0, id: 0, kind: 0))
    private var stagedCount = 0
    private let cursor: Column<Int32>

    public init(width: Float, height: Float, cellSize: Float) {
        self.cellSize = cellSize
        invCell = 1 / cellSize
        cols = max(1, Int((width / cellSize).rounded(.up)))
        rows = max(1, Int((height / cellSize).rounded(.up)))
        start = Column(capacity: cols * rows + 1, fill: 0)
        cursor = Column(capacity: cols * rows + 1, fill: 0)
    }

    @inline(__always) func cellX(_ x: Float) -> Int {
        let c = Int((x * invCell).rounded(.down))
        return c < 0 ? 0 : c >= cols ? cols - 1 : c
    }

    @inline(__always) func cellY(_ y: Float) -> Int {
        let c = Int((y * invCell).rounded(.down))
        return c < 0 ? 0 : c >= rows ? rows - 1 : c
    }

    func clear() { stagedCount = 0 }

    @inline(__always) func add(_ item: GridItem) {
        if stagedCount == staged.capacity { staged.reserve(stagedCount + 1) }
        staged[stagedCount] = item
        stagedCount += 1
    }

    /// Per-chunk cell counts for the parallel build (chunks × cells), allocated on first use.
    private var histogram: Column<Int32>?

    /// Counting sort; parallel for big item counts (same result as `buildSerial`: chunks keep order).
    func build() {
        let chunks = min(Parallel.cores, 16)
        if Parallel.enabled && chunks > 1 && stagedCount >= 8192 { buildParallel(chunks) } else { buildSerial() }
    }

    /// Parallel counting sort: each chunk of items counts into its own histogram row; a parallel scan
    /// over cell blocks turns counts into write offsets; each chunk scatters its items.
    private func buildParallel(_ chunks: Int) {
        let cells = cols * rows
        if histogram == nil || histogram!.capacity < chunks * cells {
            histogram = Column(capacity: chunks * cells, fill: 0)
        }
        let hist = histogram!.base
        let start = self.start.base, staged = self.staged.base
        let inv = invCell, cols = self.cols, maxX = cols - 1, maxY = rows - 1
        let n = stagedCount
        @inline(__always) func clampCell(_ v: Float, _ max: Int) -> Int {
            let c = Int((v * inv).rounded(.down))
            return c < 0 ? 0 : c > max ? max : c
        }

        // 1. count
        Parallel.run(chunks) { k in
            let row = hist + k * cells
            row.update(repeating: 0, count: cells)
            for i in n * k / chunks ..< n * (k + 1) / chunks {
                let it = staged[i]
                let x0 = clampCell(it.x - it.r, maxX), x1 = clampCell(it.x + it.r, maxX)
                let y0 = clampCell(it.y - it.r, maxY), y1 = clampCell(it.y + it.r, maxY)
                for cy in y0 ... y1 { for cx in x0 ... x1 { row[cy * cols + cx] += 1 } }
            }
        }

        // 2. scan, parallel over blocks of cells: block totals → serial scan of blocks → offsets
        let blocks = chunks * 4
        var blockBase = [Int32](repeating: 0, count: blocks + 1)
        blockBase.withUnsafeMutableBufferPointer { bb in
            let base = bb.baseAddress!
            Parallel.run(blocks) { b in
                var sum: Int32 = 0
                for c in cells * b / blocks ..< cells * (b + 1) / blocks {
                    for k in 0 ..< chunks { sum += hist[k * cells + c] }
                }
                base[b + 1] = sum
            }
            for b in 0 ..< blocks { base[b + 1] += base[b] }
            Parallel.run(blocks) { b in
                var running = base[b]
                for c in cells * b / blocks ..< cells * (b + 1) / blocks {
                    start[c] = running
                    for k in 0 ..< chunks {
                        let v = hist[k * cells + c]
                        hist[k * cells + c] = running // becomes this chunk's write cursor for cell c
                        running += v
                    }
                }
            }
            start[cells] = base[blocks]
        }

        // 3. scatter
        let total = Int(start[cells])
        if total > items.capacity { items.reserve(total) }
        let items = self.items.base
        Parallel.run(chunks) { k in
            let row = hist + k * cells
            for i in n * k / chunks ..< n * (k + 1) / chunks {
                let it = staged[i]
                let x0 = clampCell(it.x - it.r, maxX), x1 = clampCell(it.x + it.r, maxX)
                let y0 = clampCell(it.y - it.r, maxY), y1 = clampCell(it.y + it.r, maxY)
                for cy in y0 ... y1 {
                    for cx in x0 ... x1 {
                        let c = cy * cols + cx
                        items[Int(row[c])] = it
                        row[c] += 1
                    }
                }
            }
        }
    }

    /// Counting sort of the staged items into cells (single thread).
    func buildSerial() {
        let cells = cols * rows
        let start = self.start.base, staged = self.staged.base
        let inv = invCell, cols = self.cols, maxX = cols - 1, maxY = rows - 1
        @inline(__always) func clampCell(_ v: Float, _ max: Int) -> Int {
            let c = Int((v * inv).rounded(.down))
            return c < 0 ? 0 : c > max ? max : c
        }
        start.update(repeating: 0, count: cells + 1)
        var total = 0
        for k in 0 ..< stagedCount {
            let it = staged[k]
            let x0 = clampCell(it.x - it.r, maxX), x1 = clampCell(it.x + it.r, maxX)
            let y0 = clampCell(it.y - it.r, maxY), y1 = clampCell(it.y + it.r, maxY)
            for cy in y0 ... y1 {
                for cx in x0 ... x1 { start[cy * cols + cx + 1] += 1 }
            }
            total += (x1 - x0 + 1) * (y1 - y0 + 1)
        }
        for c in 0 ..< cells { start[c + 1] += start[c] }
        if total > items.capacity { items.reserve(total) }
        let cursor = self.cursor.base, items = self.items.base
        cursor.update(from: start, count: cells)
        for k in 0 ..< stagedCount {
            let it = staged[k]
            let x0 = clampCell(it.x - it.r, maxX), x1 = clampCell(it.x + it.r, maxX)
            let y0 = clampCell(it.y - it.r, maxY), y1 = clampCell(it.y + it.r, maxY)
            for cy in y0 ... y1 {
                for cx in x0 ... x1 {
                    let c = cy * cols + cx
                    items[Int(cursor[c])] = it
                    cursor[c] += 1
                }
            }
        }
    }

    /// Stages `count` items produced by `make` (reserves once, writes through a raw pointer).
    @inline(__always) func addAll(_ count: Int, _ make: (Int, UnsafeMutablePointer<GridItem>) -> Int) {
        if stagedCount + count > staged.capacity { staged.reserve(stagedCount + count) }
        stagedCount += make(count, staged.base + stagedCount)
    }
}
