import Foundation
import Synchronization
import Core

/// Runs the simulation on its own thread, as fast as the speed setting allows (turbo = flat out).
///
/// Sharing with the main thread is a plain lock: the sim thread holds it for one tick at a time; the
/// main thread takes it to read the world (building a frame, HUD numbers, saving) or change settings.
/// The lock isn't fair, so a waiting reader raises `readers` and the sim thread steps aside after the
/// current tick — the frame never waits more than one tick (~1 ms).
final class SimRunner: @unchecked Sendable {
    private let lock = NSLock()
    /// Only touch inside `read` / `write`.
    private var simulation: Simulation
    private let readers = Atomic<Int>(0)

    // Settings: written by the main thread, read by the sim thread every tick
    private let pausedFlag = Atomic<Bool>(false)
    private let turboFlag = Atomic<Bool>(false)
    /// Target ticks per second when not in turbo.
    private let rate = Atomic<Int>(60)

    // Counters for the HUD (read and reset by the main thread)
    private let ticks = Atomic<Int>(0)
    private let busyNanos = Atomic<Int>(0)

    init(_ simulation: Simulation) {
        self.simulation = simulation
        let thread = Thread { [weak self] in self?.loop() }
        thread.name = "simulation"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    var paused: Bool {
        get { pausedFlag.load(ordering: .relaxed) }
        set { pausedFlag.store(newValue, ordering: .relaxed) }
    }

    var turbo: Bool {
        get { turboFlag.load(ordering: .relaxed) }
        set { turboFlag.store(newValue, ordering: .relaxed) }
    }

    var ticksPerSecond: Int {
        get { rate.load(ordering: .relaxed) }
        set { rate.store(max(1, newValue), ordering: .relaxed) }
    }

    /// Exclusive access to the simulation from the main thread (reads and settings changes).
    @discardableResult
    func read<T>(_ body: (Simulation) throws -> T) rethrows -> T {
        readers.add(1, ordering: .relaxed)
        lock.lock()
        readers.subtract(1, ordering: .relaxed)
        defer { lock.unlock() }
        return try body(simulation)
    }

    /// For the renderer: lock in `onFrame`, unlock in `afterBuild` (split across two callbacks).
    func beginRead() {
        readers.add(1, ordering: .relaxed)
        lock.lock()
        readers.subtract(1, ordering: .relaxed)
    }

    func endRead() { lock.unlock() }

    /// Swaps in another world (new world, loaded save).
    func replace(_ sim: Simulation) {
        read { _ in simulation = sim }
    }

    /// Ticks done and seconds spent ticking since the last call.
    func takeCounters() -> (ticks: Int, seconds: Double) {
        (ticks.exchange(0, ordering: .relaxed), Double(busyNanos.exchange(0, ordering: .relaxed)) / 1e9)
    }

    private func loop() {
        var next = DispatchTime.now().uptimeNanoseconds
        while true {
            if paused {
                usleep(5000)
                next = DispatchTime.now().uptimeNanoseconds
                continue
            }
            if turbo {
                stepOnce()
            } else {
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= next {
                    stepOnce()
                    next += UInt64(1e9) / UInt64(ticksPerSecond)
                    if next + 100_000_000 < now { next = now } // fell far behind: don't try to catch up
                } else {
                    usleep(UInt32(min(2000, (next - now) / 1000)))
                }
            }
            // Let a waiting reader (a frame, the HUD) in before the next tick
            while readers.load(ordering: .relaxed) > 0 { sched_yield() }
        }
    }

    private func stepOnce() {
        lock.lock()
        let t0 = DispatchTime.now().uptimeNanoseconds
        simulation.step()
        let dt = DispatchTime.now().uptimeNanoseconds - t0
        lock.unlock()
        ticks.add(1, ordering: .relaxed)
        busyNanos.add(Int(dt), ordering: .relaxed)
    }
}
