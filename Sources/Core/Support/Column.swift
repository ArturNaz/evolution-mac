/// Growable buffer with a stable raw pointer: no copy-on-write, no exclusivity checks,
/// no retain/release on access. Parallel phases write disjoint rows from many threads,
/// which Swift arrays don't allow safely.
///
/// `stride` > 1 stores fixed-size rows (e.g. 8 ray slots per creature, a whole brain per creature).
public final class Column<T: BitwiseCopyable>: AnyColumn {
    public private(set) var base: UnsafeMutablePointer<T>
    /// Capacity in rows.
    public private(set) var capacity: Int
    public let stride: Int
    private let fill: T

    public init(stride: Int = 1, capacity: Int = 64, fill: T) {
        self.stride = stride
        self.capacity = max(1, capacity)
        self.fill = fill
        base = .allocate(capacity: self.capacity * stride)
        base.initialize(repeating: fill, count: self.capacity * stride)
    }

    deinit { base.deallocate() }

    /// Flat element index (row * stride + k for strided columns).
    @inline(__always) public subscript(i: Int) -> T {
        get { base[i] }
        set { base[i] = newValue }
    }

    /// Pointer to the first element of a row.
    @inline(__always) public func row(_ r: Int) -> UnsafeMutablePointer<T> {
        base + r * stride
    }

    /// Makes room for at least `rows` rows (doubling), keeping contents.
    public func reserve(_ rows: Int) {
        guard rows > capacity else { return }
        var n = capacity
        while n < rows { n *= 2 }
        let p = UnsafeMutablePointer<T>.allocate(capacity: n * stride)
        p.initialize(from: base, count: capacity * stride)
        (p + capacity * stride).initialize(repeating: fill, count: (n - capacity) * stride)
        base.deallocate()
        base = p
        capacity = n
    }

    public func copyRow(from: Int, to: Int) {
        guard from != to else { return }
        (base + to * stride).update(from: base + from * stride, count: stride)
    }

    public func fillRow(_ r: Int, with value: T) {
        (base + r * stride).update(repeating: value, count: stride)
    }
}

/// Lets a store grow / swap-remove all its columns in one loop (cold path only).
public protocol AnyColumn: AnyObject {
    func reserve(_ rows: Int)
    func copyRow(from: Int, to: Int)
}
