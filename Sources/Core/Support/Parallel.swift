import Foundation

/// Splits `0..<count` into chunks and runs them on all cores.
/// Small counts run inline: dispatching costs more than it saves.
public enum Parallel {
    /// Rows per chunk. Big enough to amortise dispatch, small enough to balance load
    /// (creatures differ a lot in cost: some think this tick, some don't).
    public static var chunk = 256
    /// Set to false to run everything on one thread (debugging, comparisons).
    public static var enabled = true

    static let cores = ProcessInfo.processInfo.activeProcessorCount

    /// Runs `body(k)` for k in 0..<count on all cores (no size check — caller decides it's worth it).
    @inline(__always)
    static func run(_ count: Int, _ body: (Int) -> Void) {
        if count == 1 { body(0) } else { DispatchQueue.concurrentPerform(iterations: count, execute: body) }
    }

    public static func forEach(_ count: Int, _ body: (Range<Int>) -> Void) {
        guard enabled, count > chunk * 2, cores > 1 else {
            body(0 ..< count)
            return
        }
        let chunks = min(cores * 4, (count + chunk - 1) / chunk)
        DispatchQueue.concurrentPerform(iterations: chunks) { c in
            body(count * c / chunks ..< count * (c + 1) / chunks)
        }
    }
}
