/// Gene types. Every gene is stored normalized to [0, 1]; the spec maps it to its real range
/// when read. That way mutation is one generic loop over a flat Float row.
public struct GeneSpec: Sendable {
    public enum Kind: Sendable { case float, int, bool }

    public let name: String
    public let kind: Kind
    public let min: Float
    public let max: Float
    /// Real value (bools: 0/1); nil = random in fresh genomes.
    public let defaultValue: Float?

    public static func float(_ name: String, _ min: Float, _ max: Float, _ def: Float? = nil) -> GeneSpec {
        GeneSpec(name: name, kind: .float, min: min, max: max, defaultValue: def)
    }

    public static func int(_ name: String, _ min: Float, _ max: Float, _ def: Float? = nil) -> GeneSpec {
        GeneSpec(name: name, kind: .int, min: min, max: max, defaultValue: def)
    }

    public static func bool(_ name: String, _ def: Bool? = nil) -> GeneSpec {
        GeneSpec(name: name, kind: .bool, min: 0, max: 1, defaultValue: def.map { $0 ? 1 : 0 })
    }

    /// real value → [0, 1]
    func normalize(_ value: Float) -> Float {
        if kind == .bool { return value >= 0.5 ? 1 : 0 }
        return max == min ? 0 : clamp01((value - min) / (max - min))
    }
}

public struct MutationOptions: Sendable {
    /// Chance per gene to change.
    public var rate: Float
    /// Std-dev of the change, in normalized units (0.1 = 10% of the gene's range).
    public var strength: Float
    /// Chance per bool gene to flip.
    public var flipRate: Float

    public init(rate: Float, strength: Float, flipRate: Float? = nil) {
        self.rate = rate
        self.strength = strength
        self.flipRate = flipRate ?? rate
    }
}

/// Describes the genes: names, order, ranges. Adding a gene = adding a line to the definition;
/// mutation and saving pick it up automatically. Genomes themselves are plain Float rows
/// (in the creature store / hall of fame), the schema only interprets them.
public final class GenomeSchema: @unchecked Sendable {
    public let specs: [GeneSpec]
    public var count: Int { specs.count }
    private let index: [String: Int]
    private let isBool: [Bool]

    public init(_ specs: [GeneSpec]) {
        self.specs = specs
        var index: [String: Int] = [:]
        for (i, s) in specs.enumerated() {
            precondition(index[s.name] == nil, "Duplicate gene \(s.name)")
            index[s.name] = i
        }
        self.index = index
        isBool = specs.map { $0.kind == .bool }
    }

    public func indexOf(_ name: String) -> Int {
        guard let i = index[name] else { fatalError("Unknown gene \"\(name)\"") }
        return i
    }

    /// Real value of a float/int gene (ints are rounded).
    @inline(__always) public func number(_ g: UnsafePointer<Float>, _ i: Int) -> Float {
        let s = specs[i]
        if s.kind == .bool { return g[i] }
        let v = s.min + g[i] * (s.max - s.min)
        return s.kind == .int ? v.rounded() : v
    }

    @inline(__always) public func flag(_ g: UnsafePointer<Float>, _ i: Int) -> Bool {
        g[i] >= 0.5
    }

    /// Every gene uniformly random.
    public func randomize(_ g: UnsafeMutablePointer<Float>, _ random: Random) {
        for i in 0 ..< count {
            g[i] = isBool[i] ? (random.float() < 0.5 ? 1 : 0) : random.float()
        }
    }

    /// Defaults where given, random otherwise.
    public func defaults(_ g: UnsafeMutablePointer<Float>, _ random: Random) {
        randomize(g, random)
        for (i, s) in specs.enumerated() {
            if let d = s.defaultValue { g[i] = s.normalize(d) }
        }
    }

    /// In place. Bools flip, numbers get Gaussian noise (clamped).
    public func mutate(_ g: UnsafeMutablePointer<Float>, _ o: MutationOptions, _ random: Random) {
        for i in 0 ..< count {
            if isBool[i] {
                if random.float() < o.flipRate { g[i] = 1 - g[i] }
            } else if random.float() < o.rate {
                g[i] = clamp01(g[i] + random.gaussian() * o.strength)
            }
        }
    }

    /// `[geneName: normalizedValue]` — by name, so saves survive schema changes.
    public func toDictionary(_ g: UnsafePointer<Float>) -> [String: Float] {
        var out: [String: Float] = [:]
        for (i, s) in specs.enumerated() { out[s.name] = g[i] }
        return out
    }

    /// Rebuilds a genome saved with toDictionary(). New genes get defaults, removed ones are ignored.
    public func fromDictionary(_ data: [String: Float], into g: UnsafeMutablePointer<Float>, _ random: Random) {
        defaults(g, random)
        for (name, value) in data {
            if let i = index[name], value.isFinite { g[i] = clamp01(value) }
        }
    }
}

@inline(__always) func clamp01(_ v: Float) -> Float {
    v < 0 ? 0 : v > 1 ? 1 : v
}
