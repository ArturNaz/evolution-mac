import Foundation

/// Feedforward network with a fixed architecture, stored as flat Float rows (one row per creature
/// in a single big buffer). Layout per layer (inputs n → outputs m), same as the browser version:
///   [ W: m×n row-major (W[j][i] at j*n + i) | b: m ]
/// Sigmoid activation everywhere.
public enum Brain {
    /// What the eyes distinguish: one input per channel per ray.
    public static let sightChannels = 3
    /// speed, energy, maturity, can-afford-litter, age, medium density, ground grip, bias
    public static let otherInputs = 8
    /// Memory cells: extra outputs that come back as inputs at the next thought. Lets the brain keep
    /// state ("just saw food on the left", "searching for a while") instead of reacting only to now.
    public static let memory = 4
    public static let inputs = MAX_RAYS * sightChannels + otherInputs + memory // 36
    public static let hidden = 12
    /// turn, throttle, reproduce, then the memory cells.
    public static let actions = 3
    public static let outputs = actions + memory
    public static let layers = [inputs, hidden, outputs]
    public static let paramCount = hidden * inputs + hidden + outputs * hidden + outputs

    public static func randomize(_ p: UnsafeMutablePointer<Float>, _ random: Random) {
        for i in 0 ..< paramCount { p[i] = random.float() * 2 - 1 }
    }

    /// Each weight/bias: with probability `rate`, add Gaussian noise of std `strength`.
    public static func mutate(_ p: UnsafeMutablePointer<Float>, rate: Float, strength: Float, _ random: Random) {
        for i in 0 ..< paramCount where random.float() < rate {
            p[i] += random.gaussian() * strength
        }
    }

    @inline(__always) static func sigmoid(_ x: Float) -> Float {
        1 / (1 + exp(-x))
    }

    /// Forward pass. Allocation-free and thread-safe (only touches the given buffers).
    @inline(__always)
    public static func predict(_ p: UnsafePointer<Float>, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) {
        // Explicit SIMD: the compiler won't vectorise a float sum by itself (it keeps the order).
        // Inputs in chunks of 8 + a scalar tail; 12 hidden = SIMD8 + SIMD4.
        assert(hidden == 12, "Brain.predict's hidden layer layout assumes 12 neurons")
        let raw = UnsafeRawPointer(input)
        let chunks = inputs / 8, tail = chunks * 8
        let b1 = hidden * inputs
        var h = (SIMD8<Float>(), SIMD4<Float>())
        for j in 0 ..< hidden {
            let rowP = p + j * inputs
            let row = UnsafeRawPointer(rowP)
            var acc = SIMD8<Float>()
            for k in 0 ..< chunks {
                acc += row.loadUnaligned(fromByteOffset: k * 32, as: SIMD8<Float>.self)
                    * raw.loadUnaligned(fromByteOffset: k * 32, as: SIMD8<Float>.self)
            }
            var sum = p[b1 + j] + acc.sum()
            for i in tail ..< inputs { sum += rowP[i] * input[i] }
            let v = sigmoid(sum)
            if j < 8 { h.0[j] = v } else { h.1[j - 8] = v }
        }
        let w2 = b1 + hidden
        let b2 = w2 + outputs * hidden
        for j in 0 ..< outputs {
            let row = UnsafeRawPointer(p + w2 + j * hidden)
            let sum = (row.loadUnaligned(as: SIMD8<Float>.self) * h.0).sum()
                + (row.loadUnaligned(fromByteOffset: 32, as: SIMD4<Float>.self) * h.1).sum()
            output[j] = sigmoid(p[b2 + j] + sum)
        }
    }
}
