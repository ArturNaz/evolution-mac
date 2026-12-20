/// "Call me back at tick T" for many small ids, O(1) per event: a ring of buckets indexed by
/// T mod size. Events further than `size` ticks ahead just stay in their bucket until their lap.
/// Replaces "scan everything every tick and check its timer".
struct TimerWheel {
    private static let size = 4096
    private static let mask = size - 1
    /// Packed (tick << 32 | id).
    private var buckets = [[UInt64]](repeating: [], count: TimerWheel.size)
    private var due: [UInt32] = []

    /// Schedules `id` at tick `at` (at least the next tick after `now`).
    mutating func schedule(_ id: UInt32, at: Int, now: Int) {
        let t = max(at, now + 1)
        buckets[t & Self.mask].append(UInt64(t) << 32 | UInt64(id))
    }

    /// Ids due exactly at `now` (call once per tick, every tick). The result is valid until the next call.
    mutating func take(_ now: Int) -> [UInt32] {
        due.removeAll(keepingCapacity: true)
        let b = now & Self.mask
        guard !buckets[b].isEmpty else { return due }
        var keep = 0
        let list = buckets[b]
        buckets[b].withUnsafeMutableBufferPointer { out in
            for e in list {
                if Int(e >> 32) <= now { due.append(UInt32(truncatingIfNeeded: e)) } else { out[keep] = e; keep += 1 }
            }
        }
        buckets[b].removeLast(buckets[b].count - keep)
        return due
    }

    mutating func removeAll() {
        for b in buckets.indices { buckets[b].removeAll() }
    }
}

/// Set of slot ids with O(1) insert / remove / contains (dense array + position per slot).
/// Removal swaps the last element in, so order is not kept.
struct IndexedSet {
    private(set) var items: [Int32] = []
    private var position: [Int32] = []

    var count: Int { items.count }

    func contains(_ id: Int) -> Bool { id < position.count && position[id] >= 0 }

    mutating func insert(_ id: Int) {
        if id >= position.count { position += [Int32](repeating: -1, count: max(1024, id + 1 - position.count)) }
        guard position[id] < 0 else { return }
        position[id] = Int32(items.count)
        items.append(Int32(id))
    }

    mutating func remove(_ id: Int) {
        guard contains(id) else { return }
        let at = Int(position[id])
        let last = items.removeLast()
        if at < items.count {
            items[at] = last
            position[Int(last)] = Int32(at)
        }
        position[id] = -1
    }
}
