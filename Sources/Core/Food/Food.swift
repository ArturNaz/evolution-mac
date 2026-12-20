import Synchronization

/// Each biome feeds its residents differently; the kind is mostly for looks and stats.
public enum FoodKind: UInt8, CaseIterable, Sendable {
    case grass, fruit, insect, plankton, date, moss, algae

    public var energy: Float { FOOD_KINDS[Int(rawValue)].energy }
    public var radius: Float { FOOD_KINDS[Int(rawValue)].radius }
}

public struct FoodKindDef: Sendable {
    public let name: String
    public let energy: Float
    public let radius: Float
    /// sRGB 0…1.
    public let color: SIMD3<Float>
}

private func rgb(_ hex: UInt32) -> SIMD3<Float> {
    SIMD3(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF)) / 255
}

public let FOOD_KINDS: [FoodKindDef] = [
    FoodKindDef(name: "grass", energy: 15, radius: 2.5, color: rgb(0x9BE07A)),
    FoodKindDef(name: "fruit", energy: 45, radius: 3.5, color: rgb(0xFF8A5C)),
    FoodKindDef(name: "insect", energy: 10, radius: 2, color: rgb(0xE8E070)),
    FoodKindDef(name: "plankton", energy: 40, radius: 2.5, color: rgb(0x8FE8FF)),
    FoodKindDef(name: "date", energy: 60, radius: 3.5, color: rgb(0xFFC04D)),
    FoodKindDef(name: "moss", energy: 20, radius: 2.5, color: rgb(0x6FCF8F)),
    FoodKindDef(name: "algae", energy: 20, radius: 2.5, color: rgb(0x4FD1A8)),
]

/// Where a pellet came from, for regrowth bookkeeping.
public enum FoodOrigin: UInt8, Sendable {
    case none, grass, moss, algae, tree, oasis
}

/// Passive energy pellets in a pool with a free list (no allocation per pellet).
/// Who eats a pellet is decided by the physics (first creature to touch it);
/// where/when it appears and disappears by the FoodSystem.
public final class FoodPool {
    /// Slots ever used (live + free). Iterate `0..<slots` and check `alive`.
    public private(set) var slots = 0
    public let x = Column<Float>(capacity: 1024, fill: 0)
    public let y = Column<Float>(capacity: 1024, fill: 0)
    public let kind = Column<UInt8>(capacity: 1024, fill: 0)
    public let energy = Column<Float>(capacity: 1024, fill: 0)
    public let radius = Column<Float>(capacity: 1024, fill: 0)
    public let alive = Column<Bool>(capacity: 1024, fill: false)
    /// Set by the eater, so the FoodSystem can tell "eaten" from "expired".
    let eaten = Column<Bool>(capacity: 1024, fill: false)
    /// Tick at which it disappears on its own; -1 = never.
    let expiresAt = Column<Int>(capacity: 1024, fill: -1)
    /// Carried by the river current.
    let drifting = Column<Bool>(capacity: 1024, fill: false)
    let originKind = Column<UInt8>(capacity: 1024, fill: 0)
    let originIndex = Column<Int32>(capacity: 1024, fill: -1)
    /// Pellets eaten this tick, appended by the (parallel) collision phase; the FoodSystem drains it.
    let eatenList = Column<Int32>(capacity: 1024, fill: 0)
    let eatenCount = Atomic<Int>(0)
    private var free: [Int32] = []
    /// Released slots wait here until the food grid is rebuilt: the grid may still reference them,
    /// and a reused slot would put a "ghost" pellet at the old grid position.
    private var pendingFree: [Int32] = []

    private lazy var columns: [AnyColumn] = [x, y, kind, energy, radius, alive, eaten, expiresAt, drifting, originKind, originIndex]

    public init() {}

    func spawn(_ px: Float, _ py: Float, _ k: FoodKind) -> Int {
        let i: Int
        if let f = free.popLast() {
            i = Int(f)
        } else {
            i = slots
            if i + 1 > x.capacity { for c in columns { c.reserve(i + 1) } }
            slots += 1
        }
        x[i] = px
        y[i] = py
        kind[i] = k.rawValue
        energy[i] = k.energy
        radius[i] = k.radius
        alive[i] = true
        eaten[i] = false
        expiresAt[i] = -1
        drifting[i] = false
        originKind[i] = FoodOrigin.none.rawValue
        originIndex[i] = -1
        return i
    }

    /// Returns a dead slot to the free list (after the FoodSystem did its bookkeeping).
    func release(_ i: Int) {
        alive[i] = false
        pendingFree.append(Int32(i))
    }

    /// Room for every slot to be eaten in one tick (call before the collision phase).
    func reserveEatenList() {
        if eatenList.capacity < slots { eatenList.reserve(slots) }
    }

    /// Called right after the food grid is rebuilt: released slots can be reused now.
    func recycle() {
        free += pendingFree
        pendingFree.removeAll(keepingCapacity: true)
    }
}
