/// Rolling-window measurements of how EFFECTIVE the population is (unlike best fitness, which is
/// an all-time record and only goes up). Samples cumulative counters every `every` ticks and diffs
/// the window ends. Also keeps a long-term history for charts.
public final class MetricsSystem {
    public struct Metrics: Sendable {
        /// Ticks covered by the window (grows up to `window` after start).
        public var span = 0
        public var birthsPer1k: Float = 0
        /// Average age of creatures that died in the window.
        public var ageAtDeath: Float = 0
        /// Pellets eaten per creature per 1000 ticks — foraging efficiency.
        public var eatenPerCreature1k: Float = 0
        /// Children per 100 pellets eaten — how well food turns into offspring.
        public var birthsPer100Food: Float = 0
    }

    /// One point of the long-term history (x = evolution tick).
    public struct HistoryPoint: Sendable, Codable {
        public var tick: Int
        public var population: Int
        public var eatenPerCreature1k: Float
        public var birthsPer100Food: Float
        public var ageAtDeath: Float
    }

    private struct Sample {
        var tick: Int
        var births: Int
        var deaths: Int
        var deathAge: Double
        var eaten: Int
        /// Sum of population sizes over ticks (for the average population).
        var populationTicks: Double
    }

    /// History length cap: when full, every other point is dropped and the interval doubles.
    static let maxHistory = 300

    public private(set) var history: [HistoryPoint] = []
    public private(set) var historyEvery = 500
    private var tick = 0
    private var populationTicks: Double = 0
    private var samples: [Sample] = []
    private let window: Int
    private let every: Int

    init(window: Int = 5000, every: Int = 100) {
        self.window = window
        self.every = every
    }

    /// Loading a save: charts continue where they were.
    func restore(history: [HistoryPoint], every: Int) {
        self.history = Array(history.suffix(Self.maxHistory))
        historyEvery = max(1, every)
    }

    func update(evolution: Evolution, food: FoodSystem, population: Int) {
        tick += 1
        populationTicks += Double(population)
        recordHistory(evolutionTick: evolution.tick, population: population)
        if tick % every != 0 && !samples.isEmpty { return }
        let t = evolution.totals
        samples.append(Sample(tick: tick, births: t.births, deaths: t.deaths, deathAge: t.deathAge,
                              eaten: food.eatenTotal, populationTicks: populationTicks))
        if samples.count > window / every + 1 { samples.removeFirst() }
    }

    private func recordHistory(evolutionTick: Int, population: Int) {
        guard evolutionTick % historyEvery == 0 else { return }
        let m = current()
        guard m.span > 0 else { return }
        history.append(HistoryPoint(tick: evolutionTick, population: population,
                                    eatenPerCreature1k: m.eatenPerCreature1k,
                                    birthsPer100Food: m.birthsPer100Food, ageAtDeath: m.ageAtDeath))
        if history.count > Self.maxHistory {
            history = history.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
            historyEvery *= 2
        }
    }

    public func current() -> Metrics {
        guard let first = samples.first, let last = samples.last, last.tick > first.tick else { return Metrics() }
        let span = last.tick - first.tick
        let fs = Float(span)
        let births = Float(last.births - first.births)
        let deaths = last.deaths - first.deaths
        let eaten = Float(last.eaten - first.eaten)
        let avgPopulation = Float((last.populationTicks - first.populationTicks) / Double(span))
        var m = Metrics()
        m.span = span
        m.birthsPer1k = births / fs * 1000
        m.ageAtDeath = deaths > 0 ? Float((last.deathAge - first.deathAge) / Double(deaths)) : 0
        m.eatenPerCreature1k = avgPopulation > 0 ? eaten / avgPopulation / fs * 1000 : 0
        m.birthsPer100Food = eaten > 0 ? births / eaten * 100 : 0
        return m
    }
}
