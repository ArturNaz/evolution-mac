import SwiftUI
import Charts
import Core

/// Right-side panel: controls, numbers, charts, population traits, where creatures live, settings.
struct Panel: View {
    @ObservedObject var controller: SimController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                controls
                Section("Популяция") { population }
                Section("Эффективность во времени") { charts }
                Section("Черты популяции (средние)") { traits }
                Section("Где живут") { biomes }
                Section("Настройки") { settings }
                Section("Вид") { view }
                help
            }
            .padding(12)
        }
        .scrollIndicators(.never)
        .frame(width: 300)
        .background(.black.opacity(0.6))
        .foregroundStyle(.white)
        .font(.system(size: 11))
    }

    // MARK: - Sections

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(controller.paused ? "▶ Пуск" : "⏸ Пауза") { controller.paused.toggle() }
                Toggle("Турбо", isOn: $controller.turbo).toggleStyle(.button)
                Spacer()
                Stepper("×\(controller.speed)", onIncrement: { controller.speed = min(64, controller.speed * 2) },
                        onDecrement: { controller.speed = max(1, controller.speed / 2) })
                    .disabled(controller.turbo)
            }
            Button { openWindow(id: "handbook") } label: {
                Label("Справочник (I)", systemImage: "book").frame(maxWidth: .infinity)
            }
            HStack(spacing: 6) {
                Button("Сохранить") { controller.save() }
                Button("Новый мир…") { confirmNewWorld = true }
                Spacer()
                Text(savedText).foregroundStyle(.white.opacity(0.5))
            }
        }
        .confirmationDialog("Начать новый мир? Текущая эволюция будет потеряна.", isPresented: $confirmNewWorld) {
            Button("Новый мир", role: .destructive) { controller.newWorld() }
        }
    }

    @State private var confirmNewWorld = false
    @Environment(\.openWindow) private var openWindow

    private var savedText: String {
        guard let d = controller.lastSaved else { return "не сохранено" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return "сохр. \(f.string(from: d))"
    }

    private var population: some View {
        let s = controller.stats
        return VStack(spacing: 3) {
            Row("особей", "\(s.population)")
            Row("еды", "\(s.food)")
            Row("поколение", "макс \(s.maxGeneration) · ср \(f1(s.avgGeneration))")
            Row("рождений / смертей", "\(s.births) / \(s.deaths)")
            Row("подсажено", "\(s.seeded)")
            Row("рекорд фитнеса", String(format: "%.0f", s.bestFitness))
            Divider().overlay(.white.opacity(0.15))
            Row("съедено на особь /1k тиков", f1(s.eatenPer1k))
            Row("детей на 100 еды", f1(s.birthsPer100Food))
            Row("возраст смерти", String(format: "%.0f", s.ageAtDeath))
        }
    }

    private var charts: some View {
        let h = controller.history
        return VStack(alignment: .leading, spacing: 10) {
            if h.count < 2 {
                Text("график появится через ~1000 тиков").foregroundStyle(.white.opacity(0.5))
            } else {
                MiniChart(title: "особей", points: h.map { ($0.tick, Double($0.population)) })
                MiniChart(title: "съедено на особь /1k тиков", points: h.map { ($0.tick, Double($0.eatenPerCreature1k)) })
                MiniChart(title: "детей на 100 еды", points: h.map { ($0.tick, Double($0.birthsPer100Food)) })
                MiniChart(title: "возраст смерти", points: h.map { ($0.tick, Double($0.ageAtDeath)) })
            }
        }
    }

    private var traits: some View {
        let t = controller.traits
        return VStack(spacing: 3) {
            Row("лучей", f1(t.rays))
            Row("длина луча", String(format: "%.0f", t.rayLength))
            Row("размер сейчас", f1(t.size))
            Row("размер рождения → взрослый", "\(f1(t.birthSize)) → \(f1(t.adultSize))")
            Row("детёнышей за роды", f1(t.litter))
            Row("продолжительность жизни", String(format: "%.0f", t.lifespan))
            Row("скорость роста", String(format: "%.3f", t.growthRate))
            Row("конечностей", f1(t.limbs))
            Row("мускулы", String(format: "%.2f", t.muscle))
            Row("с хвостом", String(format: "%.0f%%", t.tail * 100))
            Row("скорость на суше / в воде", "\(f2(t.landSpeed)) / \(f2(t.waterSpeed))")
        }
    }

    private var biomes: some View {
        let counts = controller.biomes
        let total = max(1, counts.reduce(0, +))
        return VStack(spacing: 4) {
            ForEach(0 ..< min(counts.count, BIOMES.count), id: \.self) { i in
                let share = Double(counts[i]) / Double(total)
                HStack(spacing: 6) {
                    Text(Self.biomeNames[i]).frame(width: 78, alignment: .leading).foregroundStyle(.white.opacity(0.75))
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.08))
                            RoundedRectangle(cornerRadius: 2).fill(Self.color(BIOMES[i].color).opacity(0.95))
                                .frame(width: max(share > 0 ? 2 : 0, g.size.width * share))
                        }
                    }
                    .frame(height: 9)
                    Text("\(counts[i])").frame(width: 40, alignment: .trailing).monospacedDigit()
                }
            }
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            SliderRow("еды в мире", value: $controller.foodAbundance, in: 0.2 ... 3, format: "×%.1f")
            SliderRow("макс. особей", value: $controller.maxPopulation, in: controller.maxPopulationRange, step: 50, format: "%.0f")
            SliderRow("мозг думает раз в N тиков", value: $controller.thinkEvery, in: 1 ... 6, step: 1, format: "%.0f")
            SliderRow("мутация мозга: шанс", value: $controller.mutationRate, in: 0 ... 0.3, format: "%.2f")
            SliderRow("мутация мозга: сила", value: $controller.mutationStrength, in: 0 ... 1, format: "%.2f")
            SliderRow("мутация генов: шанс", value: $controller.geneMutationRate, in: 0 ... 0.2, format: "%.2f")
        }
    }

    private var view: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("лучи зрения (R)", isOn: $controller.showRays)
            Toggle("полоски энергии (B)", isOn: $controller.showEnergy)
            Toggle("миникарта (M)", isOn: $controller.showMinimap)
            Row("фигур в кадре", "\(controller.stats.shapes)")
        }
        .toggleStyle(.checkbox)
    }

    private var help: some View {
        Text("пробел — пауза · T — турбо · [ ] — скорость\nH — панель · I — справочник · F — весь мир\nколесо/щипок — зум · тянуть / WASD — двигать\nклик по миникарте — перейти")
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.5))
    }

    // MARK: - Helpers

    static let biomeNames = ["луг", "лес", "болото", "мелководье", "глубина", "пустыня", "скалы"]

    static func color(_ c: SIMD3<Float>) -> Color {
        // Biome colours are dark (made for the floor); lift them so the bars read on the dark panel
        Color(red: Double(min(1, c.x * 1.6 + 0.08)), green: Double(min(1, c.y * 1.6 + 0.08)), blue: Double(min(1, c.z * 1.6 + 0.08)))
    }

    private func f1(_ v: Float) -> String { String(format: "%.1f", v) }
    private func f2(_ v: Float) -> String { String(format: "%.2f", v) }
}

private struct Section<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            content
        }
    }
}

private struct Row: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.white.opacity(0.65))
            Spacer()
            Text(value).monospacedDigit()
        }
    }
}

private struct SliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let format: String

    init(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double? = nil, format: String) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
        self.format = format
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(label).foregroundStyle(.white.opacity(0.65))
                Spacer()
                Text(String(format: format, value)).monospacedDigit()
            }
            if let step {
                Slider(value: $value, in: range, step: step).controlSize(.mini)
            } else {
                Slider(value: $value, in: range).controlSize(.mini)
            }
        }
    }
}

/// One measure per chart (no second axis); the title names the series, the latest value is on the right.
private struct MiniChart: View {
    let title: String
    let points: [(Int, Double)]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).foregroundStyle(.white.opacity(0.65))
                Spacer()
                Text(String(format: points.last.map { $0.1 >= 100 ? "%.0f" : "%.1f" } ?? "%.1f", points.last?.1 ?? 0))
                    .monospacedDigit()
            }
            Chart {
                ForEach(points, id: \.0) { p in
                    LineMark(x: .value("тик", p.0), y: .value(title, p.1))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .foregroundStyle(Color(red: 0.45, green: 0.75, blue: 1.0))
                        .interpolationMethod(.monotone)
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.08))
                    AxisValueLabel().foregroundStyle(.white.opacity(0.45)).font(.system(size: 8))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.08))
                    AxisValueLabel().foregroundStyle(.white.opacity(0.45)).font(.system(size: 8))
                }
            }
            .frame(height: 64)
        }
    }
}
