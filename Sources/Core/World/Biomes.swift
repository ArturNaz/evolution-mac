/// Biomes differ ONLY by physics and by how food appears — no artificial penalties.
/// The same genes then work differently in each, and species separate on their own.
public enum Biome {
    public static let meadow: UInt8 = 0
    public static let forest: UInt8 = 1
    public static let swamp: UInt8 = 2
    public static let shallow: UInt8 = 3
    public static let deep: UInt8 = 4
    public static let desert: UInt8 = 5
    public static let rocks: UInt8 = 6
    public static let count = 7
}

/// What the ground/medium is like. Locomotion reads only these numbers.
/// - density: how much a moving limb can push against the medium (air ≈ 0, water = 1)
/// - grip: how well a leg can push against the ground (0 = no bottom to stand on)
/// - drag: resistance to the body moving through the medium
/// - softness: soft ground (sand, mud) — narrow feet sink, wide feet keep their grip
public struct Medium: BitwiseCopyable, Sendable {
    public var density: Float
    public var grip: Float
    public var drag: Float
    public var softness: Float
}

public struct BiomeDef: Sendable {
    public let id: UInt8
    public let name: String
    /// sRGB 0…1.
    public let color: SIMD3<Float>
    public let medium: Medium
}

private func rgb(_ hex: UInt32) -> SIMD3<Float> {
    SIMD3(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF)) / 255
}

public let BIOMES: [BiomeDef] = [
    BiomeDef(id: Biome.meadow, name: "meadow", color: rgb(0x3C5A2E), medium: Medium(density: 0, grip: 1, drag: 0.02, softness: 0)),
    BiomeDef(id: Biome.forest, name: "forest", color: rgb(0x24402A), medium: Medium(density: 0, grip: 1, drag: 0.02, softness: 0)),
    BiomeDef(id: Biome.swamp, name: "swamp", color: rgb(0x3A4A33), medium: Medium(density: 0.5, grip: 0.35, drag: 0.12, softness: 0.6)),
    BiomeDef(id: Biome.shallow, name: "shallow", color: rgb(0x2F5F73), medium: Medium(density: 1, grip: 0.45, drag: 0.06, softness: 0.3)),
    BiomeDef(id: Biome.deep, name: "deep water", color: rgb(0x1F4560), medium: Medium(density: 1, grip: 0, drag: 0.05, softness: 0)),
    BiomeDef(id: Biome.desert, name: "desert", color: rgb(0x8A7448), medium: Medium(density: 0, grip: 0.8, drag: 0.02, softness: 0.7)),
    BiomeDef(id: Biome.rocks, name: "rocks", color: rgb(0x55555A), medium: Medium(density: 0, grip: 1.1, drag: 0.02, softness: 0)),
]

/// Media in a raw buffer for hot loops (a global array access costs a lazy-init check + retain).
public let MEDIA: UnsafeMutablePointer<Medium> = {
    let p = UnsafeMutablePointer<Medium>.allocate(capacity: BIOMES.count)
    for (i, b) in BIOMES.enumerated() { p[i] = b.medium }
    return p
}()
