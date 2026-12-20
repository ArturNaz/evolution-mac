import SwiftUI
import Core

/// In-game handbook: what every biome, food, gene, sense and number means — like the encyclopedia
/// in strategy games. Physical numbers are read from the simulation's own constants (so the text
/// can't drift from the code); the explanations are hand-written. Live numbers (area, residents)
/// come from the controller.
struct Handbook: View {
    @ObservedObject var controller: SimController
    @State private var section: Topic? = .biomes

    enum Topic: String, CaseIterable, Identifiable {
        case biomes = "Биомы"
        case food = "Еда"
        case genes = "Гены"
        case movement = "Движение"
        case energy = "Энергия"
        case brain = "Мозг"
        case numbers = "Показатели"
        case controls = "Управление"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .biomes: "map"
            case .food: "leaf"
            case .genes: "list.bullet.rectangle"
            case .movement: "figure.walk"
            case .energy: "bolt"
            case .brain: "brain"
            case .numbers: "chart.xyaxis.line"
            case .controls: "keyboard"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Topic.allCases, selection: $section) { t in
                Label(t.rawValue, systemImage: t.icon).tag(t)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch section ?? .biomes {
                    case .biomes: biomes
                    case .food: food
                    case .genes: genes
                    case .movement: movement
                    case .energy: energy
                    case .brain: brain
                    case .numbers: numbers
                    case .controls: controls
                    }
                }
                .padding(20)
                .frame(maxWidth: 760, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.11))
            .foregroundStyle(.white)
        }
        .frame(minWidth: 820, minHeight: 560)
        .preferredColorScheme(.dark)
    }

    // MARK: - Biomes

    private struct BiomeInfo {
        let food: String
        let terrain: String
        let pros: String
        let cons: String
        let suits: String
    }

    private static let biomeInfo: [BiomeInfo] = [
        BiomeInfo(food: "Трава на постоянных местах: съели — отрастает через ~300 тиков (÷ «еды в мире»).",
                  terrain: "Открытая суша, твёрдый грунт. Видно далеко.",
                  pros: "Много еды, ровно разбросана; ничего не загораживает обзор.",
                  cons: "Еда мелкая (15), её быстро выедают — приходится всё время искать новые места.",
                  suits: "Ходоков с длинными ногами по бокам; дальнее зрение."),
        BiomeInfo(food: "Плоды: ~30% деревьев плодоносят, роняют плод раз в ~160 тиков, до 3 штук вокруг ствола.",
                  terrain: "Суша как луг, но густые стволы: мешают двигаться и обрывают лучи.",
                  pros: "Плод богатый (45); у своего дерева еда появляется снова и снова.",
                  cons: "Длинный луч упирается в ствол — платишь за дальность, которой нет; быстрые бьются о стволы.",
                  suits: "Манёвренных, тех, кто держится у «своего» дерева; короткие лучи."),
        BiomeInfo(food: "Насекомые появляются где угодно и живут 300–900 тиков.",
                  terrain: "Вязко: полуводная среда, ноги проскальзывают, тело тормозит. Тростник обрывает лучи, но не мешает телу.",
                  pros: "Еда появляется прямо рядом — можно ждать на месте.",
                  cons: "Еда мелкая (10) и пропадает сама; двигаться тяжело, видно плохо.",
                  suits: "Экономных «сидячих», широкие лапы/ласты (работают и в грязи)."),
        BiomeInfo(food: "Водоросли на дне (отрастают ~350 тиков); сюда же оседает плывущий планктон.",
                  terrain: "Мелкая стоячая вода: работают и ноги (дно рядом), и плавники.",
                  pros: "Богато; переходная зона — сюда могут зайти и ходоки, и пловцы.",
                  cons: "Узкая полоса вдоль берегов; и ноги, и плавники работают здесь лишь наполовину.",
                  suits: "Универсалов с широкими конечностями."),
        BiomeInfo(food: "Планктон (40): в реке появляется в верхней трети и плывёт по течению, оседает на мелководье; в озёрах появляется на месте. Живёт ~900 тиков.",
                  terrain: "Глубокая вода — дна нет, ноги бесполезны, работают только плавники и хвост. Река: сильное течение (в середине быстрее). Ручьи: слабое течение к реке. Озёра: стоячие.",
                  pros: "Самая богатая еда; ручьи связывают реку и озёра — пловец может переселяться.",
                  cons: "Течение сносит слабых; без плавников/хвоста здесь не двигаться.",
                  suits: "Пловцов: короткие быстрые плавники, хвост сзади."),
        BiomeInfo(food: "Только у оазисов: финик (60) раз в ~45 тиков, до 8 вокруг. Оазис — пятно луга с травой.",
                  terrain: "Открытая суша, мягкий песок: узкие ноги вязнут, нужна широкая стопа.",
                  pros: "Финики самые богатые; видно далеко.",
                  cons: "Между оазисами почти ничего — нужно дожить до следующего.",
                  suits: "Крупных (большой запас, экономный обмен), с широкой стопой и дальним зрением."),
        BiomeInfo(food: "Мох у подножия валунов (20), отрастает ~350 тиков.",
                  terrain: "Самый цепкий грунт. Крупные валуны: проходы, закоулки, тупики.",
                  pros: "Лучшая опора для ног; еда спрятана — конкурентов меньше.",
                  cons: "Камни обрывают обзор и движение; надо уметь обходить.",
                  suits: "Небольших и манёвренных, средние лучи."),
    ]

    private var biomes: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Биомы", "Зоны отличаются только физикой и тем, как в них появляется еда. Никаких штрафов «за чужую зону»: чужак проигрывает, потому что его тело и поведение там просто не работают.")
            let total = max(1, controller.biomes.reduce(0, +))
            ForEach(0 ..< BIOMES.count, id: \.self) { i in
                let def = BIOMES[i], info = Self.biomeInfo[i], m = def.medium
                Card {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 3).fill(Panel.color(def.color)).frame(width: 18, height: 18)
                        Text(Panel.biomeNames[i].capitalized).font(.title3.bold())
                        Spacer()
                        Text("площадь \(pct(controller.coverage[safe: i] ?? 0)) · живёт \(controller.biomes[safe: i] ?? 0) (\(pct(Float(controller.biomes[safe: i] ?? 0) / Float(total))))")
                            .foregroundStyle(Color.white.opacity(0.6)).monospacedDigit()
                    }
                    Fact("Местность", info.terrain)
                    Fact("Еда", info.food)
                    Fact("Плюсы", info.pros)
                    Fact("Минусы", info.cons)
                    Fact("Кому подходит", info.suits)
                    Text("Физика: плотность \(f(m.density)) · сцепление \(f(m.grip)) · сопротивление \(f(m.drag)) · мягкость грунта \(f(m.softness))")
                        .font(.caption).foregroundStyle(Color.white.opacity(0.6)).monospaced()
                }
            }
            Note("Плотность — насколько среда «держит» плавник (1 = вода, 0 = воздух). Сцепление — насколько ноги отталкиваются от грунта. Сопротивление тормозит тело. Мягкость — насколько вязнут узкие ноги.")
        }
    }

    // MARK: - Food

    private static let foodWhere = [
        "луг, оазисы — постоянные места, отрастает", "лес — падают с деревьев", "болото — появляются и исчезают",
        "вода — плывёт по течению, в озёрах на месте", "пустыня — вокруг оазисов", "скалы — у подножия валунов",
        "мелководье — на дне, отрастают",
    ]

    private var food: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Еда", "Существо ест кусок, коснувшись его телом. Энергия куска — в запас (не больше максимума). Если двое коснулись одного куска в один тик, достаётся тому, кто успел первым.")
            Card {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow { Text("Вид").bold(); Text("Энергия").bold(); Text("Где").bold() }
                    Divider()
                    ForEach(0 ..< FOOD_KINDS.count, id: \.self) { k in
                        let d = FOOD_KINDS[k]
                        GridRow {
                            HStack {
                                Circle().fill(Color(red: Double(d.color.x), green: Double(d.color.y), blue: Double(d.color.z))).frame(width: 9, height: 9)
                                Text(Self.foodNames[k])
                            }
                            Text(String(format: "%.0f", d.energy)).monospacedDigit()
                            Text(Self.foodWhere[k]).foregroundStyle(Color.white.opacity(0.6))
                        }
                    }
                }
            }
            Note("Ползунок «еды в мире» ускоряет или замедляет появление всей еды. Когда особей становится много, еду выедают до предела — популяция упирается в то, сколько мир успевает вырастить.")
        }
    }

    private static let foodNames = ["трава", "плод", "насекомое", "планктон", "финик", "мох", "водоросли"]

    // MARK: - Genes

    private var genes: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Гены", "Каждое существо несёт ДНК — набор чисел. Ребёнок получает копию родителя с редкими мутациями. Цена каждой черты выводится из генов (её нельзя «отключить» мутацией).")
            GeneCard("Размер при рождении", "2–6 px", "Крупный детёныш крепче и с большим запасом.", "Каждый ребёнок дороже: родитель платит его массу ×100 и половину его запаса.")
            GeneCard("Взрослый размер", "4–12 px", "Больше запас энергии, толкает других, экономнее на единицу тела (обмен ∝ масса^0,75).", "Дороже содержать, медленнее разгоняется, дольше растёт.")
            GeneCard("Взрослость", "0,5–1 от взрослого размера", "Раньше созрел — раньше рожает.", "Мелкий родитель: меньше запас, меньше детей за раз.")
            GeneCard("Скорость роста", "0–1", "Быстрее вырастает в сильного взрослого.", "Рост ест энергию (масса ×100); растёт, только пока запас > 30%.")
            GeneCard("Мускулы", "0,2–1,5", "Сила всех конечностей — быстрее и мощнее.", "Мышцы стоят энергии каждый тик.")
            GeneCard("Детёнышей за роды", "1–8 (диапазон)", "Много детей за раз — быстрее заселяет место.", "Не больше, чем унесёт взрослое тело; каждый стоит энергии. КОГДА рожать — решает мозг.")
            GeneCard("Продолжительность жизни", "2000–30000 тиков", "Долго не стареет.", "Длинная жизнь повышает базовую трату; после неё трата растёт резко (×2 на этом возрасте, ×17 на двойном).")
            GeneCard("Лучи (8 слотов)", "вкл · угол −180…180° · дальность 3–40 × радиус", "Видит еду, препятствия, других. Лучи растут вместе с телом.", "Каждый луч и каждый пиксель длины стоит энергии каждый тик.")
            GeneCard("Пары конечностей (2 слота)", "вкл · место (перед…бок…зад) · длина 0,3–3 × радиус · ширина 0,05–1 · темп 0,02–0,6 · перекос ±0,4", "Ноги/плавники; левая зеркалит правую. Длинные медленные — для суши, короткие быстрые широкие — для воды.", "Масса конечностей добавляется к телу; быстрое махание дорого. Перекос пары закручивает на суше и сносит вбок в воде.")
            GeneCard("Осевая конечность", "вкл · сзади (хвост) или спереди · длина · ширина · темп", "Хвост сзади толкает в воде и никогда не закручивает.", "На суше почти ничего не даёт, но стоит массы.")
        }
    }

    // MARK: - Movement

    private var movement: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Движение", "Конечности — числа в генах (на экране это муляж). Из них для каждой среды заранее считается: максимальная скорость, сила, поворот и цена движения.")
            Card {
                Fact("В воде", "Плавник толкает ∝ плотность × площадь лопасти × (длина × темп)². Работают короткие, быстрые, широкие. Сзади — тяга вперёд, по бокам — повороты.")
                Fact("На суше", "Нога толкает ∝ сцепление × мускулы × масса × «дотягивается ли до земли» (длина / радиус). Нужны длинные ноги по бокам; шаг ограничен длиной шага и маятником (длинная нога не машет быстро). На мягком грунте нужна широкая стопа.")
                Fact("Мощность", "Энергия на движение = сила × скорость кончика: быстрое махание дорого. Трата растёт как газ².")
                Fact("Перекос", "Если левая и правая стороны тянут по-разному, на суше тело закручивает (крутится вокруг опорной ноги), в воде — сносит вбок.")
                Fact("Течение", "Река и ручьи сносят всех; сильный пловец может плыть против.")
            }
            Note("Поэтому одно и то же тело быстро в одной среде и беспомощно в другой — водные и сухопутные расходятся сами, без ярлыков «водный/сухопутный».")
        }
    }

    // MARK: - Energy

    private var energy: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Энергия", "Ничего не бесплатно. Энергия приходит только с едой, уходит на всё остальное. Запас = 0 → смерть.")
            Card {
                Fact("Жить", "Базовая трата ∝ масса^0,75 (крупные экономнее на единицу тела) + надбавка за длинную жизнь.")
                Fact("Глаза", "0,004 за каждый луч + 0,00005 за каждый пиксель длины, каждый тик.")
                Fact("Мышцы и ноги", "Мускулы × масса каждый тик; каждая нога — немного сверху.")
                Fact("Движение", "Мощность среды × газ². Полный газ в 4 раза дороже половинного.")
                Fact("Старение", "Трата × (1 + (возраст / продолжительность)⁴).")
                Fact("Рост", "100 энергии за единицу массы.")
                Fact("Дети", "Родитель платит тело ребёнка (масса × 100) + половину его запаса. Энергия не создаётся из ничего.")
                Fact("Поворот", "Поворачивают те же конечности, поэтому поворот стоит как движение: мощность тела в этой среде × поворот². Лёгкое подруливание почти бесплатно, кручение на месте — как бег на полном газу. Закручивание от кривых конечностей отдельно не оплачивается (за него уже заплачено газом).")
            }
        }
    }

    // MARK: - Brain

    private var brain: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Мозг", "Маленькая нейросеть: \(Brain.inputs) входов → \(Brain.hidden) нейронов → \(Brain.outputs) выходов. Думает раз в \(Int(controller.thinkEvery)) тика (настройка). Мутирует при рождении, как гены.")
            Card {
                Fact("Глаза (\(MAX_RAYS) × \(Brain.sightChannels))", "Для каждого луча: насколько близко еда / препятствие / другое существо (1 = вплотную, 0 = ничего на всей длине). Пустые слоты = 0.")
                Fact("Тело", "Скорость, запас энергии, взрослость, хватает ли энергии на роды, возраст.")
                Fact("Среда", "Плотность вокруг (вода/воздух) и сцепление под ногами — то, что тело чувствует, а не название биома.")
                Fact("Память (\(Brain.memory))", "Значения ячеек памяти с прошлого раза. Мозг сам решает, что в них записать: «видел еду слева», «давно ищу»… Без памяти он реагирует только на «сейчас».")
                Fact("Выходы", "Поворот, газ, «хочу рожать» (родит, если взрослый и хватает энергии) и \(Brain.memory) ячейки памяти на следующий раз.")
            }
            Note("Мозги не обучаются при жизни — умнеют только через отбор: удачные чаще оставляют детей.")
        }
    }

    // MARK: - Numbers

    private var numbers: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Показатели панели", "Как понять, что эволюция идёт.")
            Card {
                Fact("Съедено на особь /1k тиков", "Сколько кусков в среднем находит одна особь за 1000 тиков — насколько хорошо ищут еду.")
                Fact("Детей на 100 еды", "Насколько хорошо энергия превращается в потомство.")
                Fact("Возраст смерти", "Средний возраст умерших: растёт — выживают лучше (или стратегия сместилась к долгой жизни).")
                Fact("Поколение", "Сколько поколений от первых предков. Много — быстро плодятся.")
                Fact("Подсажено", "Сколько особей добавлено искусственно, когда популяция падала ниже минимума. Не растёт — популяция держится сама.")
                Fact("Рекорд фитнеса", "Лучший за всё время (возраст + 300 за ребёнка). Только растёт, поэтому для оценки «сейчас» смотрите графики выше.")
                Fact("Черты популяции", "Средние гены живых — видно, куда идёт эволюция (лучи, размер, конечности, скорость на суше и в воде).")
                Fact("Где живут", "Сколько особей сейчас в каждом биоме.")
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Title("Управление", "")
            Card {
                Fact("Мышь", "Тянуть — двигать камеру; колесо или щипок — зум к курсору; клик по миникарте — перейти туда.")
                Fact("Клавиши", "WASD / стрелки — камера · F — весь мир · + / − — зум · пробел — пауза · T — турбо · [ ] — скорость · R — лучи · B — полоски энергии · H — панель · M — миникарта · I — справочник.")
                Fact("Сохранение", "Автоматически раз в минуту и при выходе; при запуске продолжается последний мир.")
            }
        }
    }

    // MARK: - Helpers

    private func pct(_ v: Float) -> String { String(format: "%.0f%%", v * 100) }
    private func f(_ v: Float) -> String { String(format: "%.2f", v) }
}

private struct Title: View {
    let title: String, subtitle: String
    init(_ title: String, _ subtitle: String) { self.title = title; self.subtitle = subtitle }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.largeTitle.bold())
            if !subtitle.isEmpty { Text(subtitle).foregroundStyle(Color.white.opacity(0.6)) }
        }
    }
}

private struct Card<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct Fact: View {
    let label: String, text: String
    init(_ label: String, _ text: String) { self.label = label; self.text = text }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.bold()).foregroundStyle(Color.white.opacity(0.6))
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "info.circle").foregroundStyle(Color.white.opacity(0.6)).font(.callout)
    }
}

private struct GeneCard: View {
    let name: String, range: String, plus: String, minus: String
    init(_ name: String, _ range: String, _ plus: String, _ minus: String) {
        self.name = name; self.range = range; self.plus = plus; self.minus = minus
    }
    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.headline)
                Spacer()
                Text(range).font(.caption).foregroundStyle(Color.white.opacity(0.6))
            }
            Label(plus, systemImage: "plus.circle").foregroundStyle(.green)
            Label(minus, systemImage: "minus.circle").foregroundStyle(.orange)
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
