# Evolution (native macOS)

Continuous artificial-life / evolution simulation. Creatures with neural-network brains and
genome-defined bodies live in a world of biomes, eat, grow, reproduce with mutation and die.
Nothing is scripted: niches must be occupied by evolution itself.

This is the **native port** (Swift + Metal) of a browser version (TypeScript + Vite, repo
`evolution`, usually cloned next to this one at `../evolution`). The browser version is the
**reference** for behaviour until the port catches up. **Main goal of the port: performance** —
squeeze everything out of the hardware (all CPU cores + GPU).

## Talking to the owner
- The owner writes Russian in Latin transliteration. **Reply in Russian (Cyrillic).**
- They like to **discuss before implementing** bigger changes. Ask when a design choice is theirs.
- Short measurements only; they interrupt long benchmark runs.

## Design principles (strongly held — do not "improve" them away)
1. **Continuous evolution** — steady-state, no generations/epochs.
2. **Nothing is free** — every trait has a benefit and a cost. Energy costs are *derived* from genes,
   never genes themselves (otherwise evolution just zeroes its costs).
3. **No artificial penalties.** Environments differ only *functionally*: physics + food.
   No abstract mechanics (e.g. "oxygen") to keep species apart; no hard water/land labels.
4. **No templates.** Never seed hand-designed creatures ("swimmer", "walker"). Evolution must find niches.
5. **Simple physics.** Arcade physics; limbs are a *visual mock* — their effect is one formula
   (see `docs/DECISIONS.md`, Locomotion). Don't make physics more complex.
6. **OOP + modular** at the level of modules/systems; **data-oriented** inside hot loops.

See `docs/DECISIONS.md` for decisions already made (and rejected ideas) with reasons. Read it before
proposing changes to gameplay or physics.

## Layout
```
Package.swift        Swift package (open in Xcode by double-click, or `swift build` / `swift run`)
Sources/Core/        Simulation: physics, brains, genes, food, biomes. No UI, no Metal.
Sources/Render/      Metal renderer (instanced SDF shapes). Reads Core, never mutates it.
  Shaders/           .metal source, compiled at runtime (works from Xcode and SwiftPM alike)
Sources/App/         SwiftUI window, panel, sliders, charts.
docs/ARCHITECTURE.md How the tick, threads and renderer are organised + porting plan/status.
docs/DECISIONS.md    Why things are the way they are; rejected ideas.
docs/IDEAS.md        Idea backlog with pros/cons/status (Russian, copied from the browser version).
```

## Build & run
- Xcode 26+, macOS 15+ (one dev Mac is Intel on Sequoia 15.7, the other Apple Silicon M5).
- `swift build` → `.build/debug/Evolution`, or `swift run`. In Xcode: open `Package.swift`, Run.
- Headless check (no graphics): `swift build -c release --product Headless && .build/release/Headless [ticks] [w] [h]`
  prints population, food, generations, ms/tick and the share of each tick phase.
- App debug env vars (to look at frames without screen-recording permission): `EVO_SNAPSHOT=/path.png`
  (+ `EVO_SNAPSHOT_FRAME=120`) saves a rendered frame; `EVO_ZOOM=4` zooms onto a creature;
  `EVO_TURBO=1`; `EVO_RAYS=1`; `EVO_LOG=1` prints HUD numbers to stderr;
  `EVO_UI_SNAPSHOT=/path.png` saves the SwiftUI layer (panel/minimap) after 4 s (`EVO_UI_WINDOW=Справочник`
  picks another window; `EVO_HANDBOOK=1` opens the handbook). `EVO_SAVE_DIR=/dir` keeps test runs away from
  the real save — always use it when launching the app for tests. The app loads the last
  save on launch — delete `~/Library/Application Support/Evolution/save.json` for a fresh start.
- The in-game handbook (`App/Handbook.swift`) explains every mechanic: update its texts when you change
  a mechanic.
- Runs are NOT bit-for-bit reproducible (parallel food claims) — compare settings by averaging
  several runs, not by diffing one.
- `Headless` ends with a save → load round trip and prints original vs restored population.
- `Core` and `Render` are always compiled with `-Ounchecked` (see `Package.swift`), even in Debug.
- Universal binary (Intel + ARM) for distribution: `swift build -c release --arch arm64 --arch x86_64`.

## Performance rules (hot paths: everything that runs per creature per tick)
- **Structure of arrays**: creature state in contiguous typed arrays (`x[]`, `y[]`, `energy[]` …),
  brains in one big `Float32` buffer. No per-creature class instances in hot loops.
- **No allocation inside the tick.** Pools + free lists for creatures and food; reuse slots.
- **No refcounting in hot loops (the #1 Swift trap here).** Every access to a class property that holds
  an object (`creatures.posX[i]` where `posX` is a `Column`) does an atomic retain/release. With all cores
  touching the same column objects this made the parallel phase *slower than serial* (measured: 5.3 → 1.0
  ms/tick after fixing). Rules: take raw views once per chunk (`Creatures.refs()`, `MapView`, `RayCaster`)
  and index the pointers; back-references between systems are `unowned(unsafe)` (the `Simulation` owns
  everything); profile with `sample <pid>` and look for `swift_retain` / `swift_unownedRetainStrong`.
- **No protocols / closures / existentials in inner loops.** Concrete types, `@inlinable` where it matters,
  `UnsafeMutableBufferPointer` for the hottest loops.
- **Tick phases** (see ARCHITECTURE): read-only phases run in parallel across cores; mutations that
  touch shared state (eating, births, deaths, grid) are applied in a cheap serial phase.
- Rendering is decoupled from simulation; the sim runs on its own thread as fast as allowed.
- Same code for Intel and Apple Silicon — no architecture-specific code; tune at runtime if needed
  (e.g. Metal threadgroup sizes, `storageModeShared` vs managed buffers).

## Code style
- Comments explain **why** (meaning of a formula, units, why a constant has that value), not what.
- Tunable constants live in named config structs (like `LOCOMOTION`, `ECOLOGY` in the browser version),
  keep the same names as the TS version so the two are easy to compare.
- Don't add new gameplay features during the port unless the owner asks; port first.
