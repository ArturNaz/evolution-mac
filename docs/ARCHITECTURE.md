# Architecture (target design)

Status (2026-12-20): **Core ported** (stage 1 + 2 of the porting plan): biomes/map, landscape, genome,
locomotion, brain, creatures, physics (grids, rays, collisions), food, evolution, metrics, multithreaded
creature phase. **Renderer** (stage 3): biome texture + all shapes as instanced SDF ellipses/capsules in one
draw call, camera (drag/scroll/pinch/WASD). **App** (stage 4): the sim runs on its own thread
(`App/SimRunner.swift`: one lock, held per tick; the frame takes it only while building the scene,
readers get priority so a frame waits ≤ 1 tick). Turbo ≈ 1200 ticks/s on the i9 at ~4.4k creatures.
Engine polish: tick 0.48 → 0.28 ms (1k creatures), 2.5 → 1.35 ms (4× world, 7k creatures); collisions
and the food grid are parallel, food works from event lists — see DECISIONS "Engine polish".
The creature phase (rays + brains, already parallel) is now ~half of the tick. SwiftUI panel
(numbers, Swift Charts history, trait averages, biome distribution, sliders), minimap, status line.
**Save/load** (`Core/Persistence.swift`): JSON in `~/Library/Application Support/Evolution/save.json`,
autosave every 60 s + on quit (also on Ctrl+C/SIGTERM); creatures, live food, hall of fame, totals,
chart history, settings; landscape rebuilt from the seed; genes matched by name.

Measured on Intel i9-9900K (8 cores / 16 threads), release, world 5430×3055:
~1000 creatures + ~11k food → **0.48 ms/tick** (browser version: ~7–9 ms). 4× area (~3800 creatures,
~50k food) → 1.75 ms/tick. Remaining time is mostly serial: collisions, food system, grid rebuild.

## Modules
| Module | Owns | Must not |
|---|---|---|
| `Core` | world state, tick, physics, brains, genome, food, biomes, evolution, save/load | import Metal/SwiftUI |
| `Render` | Metal pipelines, instance buffers, camera, biome texture | mutate the simulation |
| `App` | window, panel, sliders, charts, input, threads that drive sim + render | contain sim logic |

## Data layout (Core)
- `Creatures`: structure of arrays (`Column<T>` = raw growable buffer per field), dense slots, swap-remove
  on death; identity across ticks = `uid`. Hot loops use `Creatures.refs()` (raw pointers).
- Per-creature cached motion per biome (`maxSpeed, maxForce, turnRate, yawBias, sideDrift, power`)
  in a flat array `[creature × biome]`.
- Brains: one `Float32` buffer, fixed stride per creature (layers `[32, 12, 3]` like the browser version).
- Genome: normalized values in a flat `Float32` buffer, decoded into body stats at birth/growth.
- Food: pool with free list; released slots are reused only after the next food-grid rebuild (no ghosts).
- Grids (uniform, 64 px cells, CSR = flat items sorted by cell + start offsets, counting-sort rebuild):
  static (trunks, boulders, reeds; built once), creatures (every tick), food (every 4 ticks; eaten pellets
  are skipped via `alive`, new ones become visible at the next rebuild). Grid items carry x/y/r, so rays
  read a consistent snapshot while creatures move in parallel. World border = analytic walls.

## Tick phases (see `Simulation.step`)
0. **Grid snapshot** (serial): creatures every tick, food every 4 ticks.
1. **Creatures** (parallel, each writes only its own slot; rays read the snapshot): biome → every N ticks
   (staggered) rays + brain → turn / throttle / reproduce; steer, integrate, river drift, pay energy,
   gait, grow, age.
2. **Collisions** (serial): push apart, bounce, eat (first to touch). Broad phase = snapshot + margin for
   this tick's movement.
3. **Food** (serial): regrowth, drops, streams, drift.
4. **Evolution** (serial): deaths → hall of fame, births next to parents, swap-remove dead, reseeding.
5. **Metrics.**

Parallelism: `DispatchQueue.concurrentPerform` over chunks of 256 creatures (`Parallel.forEach`); no locks.
The serial phases are the next optimisation target (parallel collisions by grid strips, food system).

## Threads
- **Sim thread**: runs ticks as fast as the speed setting allows (turbo = no frame limit).
- **Main/render**: each frame takes a snapshot of what's needed for drawing (positions, angles, sizes,
  gait phase, colours) into a Metal buffer, then draws. Double-buffered so the sim never waits for the screen.

## Renderer
- Instanced SDF quads: one draw per shape kind (bodies, limb capsules, tail segments, food, obstacles,
  rays). Anti-aliased edges at any zoom.
- Biome map rendered once into a texture.
- Level of detail by zoom (skip limbs/eyes when tiny), culling outside the camera.
- `storageModeShared` buffers (Apple Silicon: zero-copy; Intel: still fine for per-frame uploads).

## Porting plan
1. Core data + math + grids + raycast + brain + genome + locomotion + creature lifecycle + food + biomes.
2. Multithreaded tick.
3. Metal renderer: biomes, bodies, limbs, tails, food, obstacles, camera/zoom, minimap.
4. SwiftUI panel: stats, charts, sliders, hotkeys, save/load to a file.
5. Later: brains and rays on the GPU (Metal compute) if the CPU becomes the bottleneck.

## Deferred engine optimizations (owner: "if the gain is small, later")

Engine is considered done (2026-12-20). Remaining headroom on CPU ≈ 1.3–1.5× total, by expected gain:
1. Build the frame outside the sim lock (copy positions under the lock, build shapes after) — turbo
   +10–30% when much is visible; cheap.
2. Faster rays (compact grid items, fewer checks per DDA step) — creature phase 1.3–1.5×.
3. Own worker pool with spin barriers instead of `concurrentPerform` (threads idle between the 5–7
   short parallel phases per tick) — 10–20%.
4. GPU brains + rays — only pays off at tens of thousands of creatures or much bigger brains.

## World 2.0 (2026-12-20)

- Default world 7680×4320 (2× area). Map: wider river, 2+ lakes (~1 per 8 M px²) with ragged shores,
  streams joining every lake to the river or to an already joined lake (one connected water network).
  Streams have a deep core with a gentle current toward the mouth; lakes are still. Moisture (swamp →
  forest → meadow → desert) is measured from ANY water. Plankton: the lake share of deep water gets
  its plankton in place, the river share upstream (drifts down).
- Brain memory: `Brain.memory` = 4 extra outputs fed back as inputs at the next thought
  (`Creatures.memory`, zeroed at birth, saved). Brain 36 → 12 → 7, 535 params. `predict` handles any
  input count (chunks of 8 + tail) but assumes 12 hidden.
- Saves with a different brain size are moved to `save-backup-<date>.json` and a new world starts.
- Handbook window (`App/Handbook.swift`, key I): physics numbers read from `BIOMES`/`FOOD_KINDS`/
  `Brain`; texts hand-written — update them when mechanics change.
