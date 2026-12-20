import Foundation

/// Fast PRNG for the simulation (xoshiro256**). Used ONLY from serial phases
/// (births, food, seeding) — parallel phases are deterministic and draw nothing.
public final class Random {
    private var s0: UInt64, s1: UInt64, s2: UInt64, s3: UInt64

    public init(seed: UInt64 = UInt64.random(in: 0 ... .max)) {
        var x = seed
        func splitmix() -> UInt64 {
            x &+= 0x9E37_79B9_7F4A_7C15
            var z = x
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        s0 = splitmix(); s1 = splitmix(); s2 = splitmix(); s3 = splitmix()
    }

    @inline(__always) public func next() -> UInt64 {
        let result = ((s1 &* 5) << 7 | (s1 &* 5) >> 57) &* 9
        let t = s1 << 17
        s2 ^= s0; s3 ^= s1; s1 ^= s2; s0 ^= s3
        s2 ^= t
        s3 = (s3 << 45) | (s3 >> 19)
        return result
    }

    /// [0, 1)
    @inline(__always) public func float() -> Float {
        Float(next() >> 40) * 0x1p-24
    }

    /// [0, 1)
    @inline(__always) public func double() -> Double {
        Double(next() >> 11) * 0x1p-53
    }

    /// [min, max)
    @inline(__always) public func range(_ min: Float, _ max: Float) -> Float {
        min + float() * (max - min)
    }

    /// Integer in [min, max], inclusive.
    @inline(__always) public func int(_ min: Int, _ max: Int) -> Int {
        guard max > min else { return min }
        return min + Int(next() % UInt64(max - min + 1))
    }

    /// Index in [0, count).
    @inline(__always) public func index(_ count: Int) -> Int {
        Int(next() % UInt64(count))
    }

    /// Standard normal (Box–Muller).
    public func gaussian() -> Float {
        var u = 0.0
        while u == 0 { u = double() }
        let v = double()
        return Float((-2 * Foundation.log(u)).squareRoot() * cos(2 * .pi * v))
    }
}

/// Seeded PRNG (mulberry32), identical to the browser version: same seed → same landscape.
public struct Mulberry32 {
    private var a: UInt32

    public init(seed: UInt32) { a = seed }

    /// [0, 1)
    public mutating func next() -> Double {
        a = a &+ 0x6D2B_79F5
        var t = a
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}
