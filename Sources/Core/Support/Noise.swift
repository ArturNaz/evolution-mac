import Foundation

/// 2D value noise with octaves (fractal), deterministic per seed. Same algorithm as the browser version.
/// `sample(x, y)` returns roughly [0, 1]; `scale` = size of the biggest features in world units.
/// Only used while generating the map (cold path), so it stays in Double.
public struct ValueNoise {
    private static let size = 256
    private let values: [Double]
    private let scale: Double
    private let octaves: Int

    public init(seed: UInt32, scale: Double, octaves: Int = 3) {
        var rng = Mulberry32(seed: seed)
        values = (0 ..< Self.size * Self.size).map { _ in rng.next() }
        self.scale = scale
        self.octaves = octaves
    }

    @inline(__always) private func lattice(_ ix: Int, _ iy: Int) -> Double {
        values[(iy & (Self.size - 1)) * Self.size + (ix & (Self.size - 1))]
    }

    private func single(_ x: Double, _ y: Double) -> Double {
        let fx0 = floor(x), fy0 = floor(y)
        let ix = Int(fx0), iy = Int(fy0)
        let smooth = { (t: Double) in t * t * (3 - 2 * t) }
        let fx = smooth(x - fx0)
        let fy = smooth(y - fy0)
        let a = lattice(ix, iy)
        let b = lattice(ix + 1, iy)
        let c = lattice(ix, iy + 1)
        let d = lattice(ix + 1, iy + 1)
        return a + (b - a) * fx + (c - a) * fy + (a - b - c + d) * fx * fy
    }

    public func callAsFunction(_ x: Double, _ y: Double) -> Double {
        var sum = 0.0, amp = 1.0, norm = 0.0
        var freq = 1 / scale
        for o in 0 ..< octaves {
            sum += single(x * freq + Double(o) * 31.7, y * freq + Double(o) * 17.3) * amp
            norm += amp
            amp *= 0.5
            freq *= 2
        }
        return sum / norm
    }
}
