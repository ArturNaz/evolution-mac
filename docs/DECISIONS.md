# Decisions

Decisions already made with the owner, and ideas that were **rejected** — with the reason.
Before proposing a change in these areas, read the reason; don't reintroduce a rejected idea
unless the owner asks.

## Evolution
- **Continuous steady-state GA**, asexual: child = copy of parent + mutation
  (brain weights: 5% rate, σ 0.2; genes: 3% rate, σ 0.1 of range; bools flip). Crossover is off.
- **Hall of fame** keeps good (brain, genome) pairs; population is reseeded up to a minimum from it.
- **Fresh (random) creatures**: life-history genes (size, litter, maturity, growth, lifespan, muscle)
  = viable defaults + noise; **body plan (limbs, tail, eye rays) fully random.**
  - *Rejected: a hand-made "swimmer" template to populate the river.* Reason: no templates —
    evolution must occupy the niche itself.
  - *Rejected: default body plan "pair of legs, no tail".* Reason: also a template; must be random.
  - Open question: seeded creatures are currently placed where their body moves best (water vs land).
    Owner was offered to remove this too; undecided.

## Reproduction
- **The brain decides WHEN** to reproduce (an output). **Genes decide HOW MANY and HOW BIG**
  (`litterMin`/`litterMax` like real animals, e.g. dogs 3–8; `birthSize`).
- **Cost of birth = energy contained in the children's mass** (mass↔energy is a world constant).
  *Rejected: a birth efficiency (~70%).* Reason: the parent already pays exactly what the children are
  made of; an extra loss is an artificial penalty.
- A parent may only give birth if it can afford the **maximum** litter; it pays for the actual number.
  Litter size is capped by what an adult can carry (otherwise random genomes were sterile).
- Children are born small (`birthSize`) and grow to `adultSize`; reproductive only after `maturity`.

## Metabolism & body
- Kleiber's law: base cost ∝ mass^0.75. Growth costs energy. Aging raises cost over `lifespan`.
- Eye rays: 8 slots (`enabled`, `angle`, `range`), **no symmetry**; range ∝ body size; each ray and
  each px of length costs energy.
- `thinkEvery` = reaction time: brain + rays every N ticks, staggered across creatures.
- *Deferred: colour from genome.*

## World (biomes)
- Moisture-based map from a seed: river → swamp → forest → meadow → desert; rocks near the source;
  classes by quantiles. Biomes: Deep, Shallow, Swamp, Forest, Meadow, Desert, Rocks.
- **A biome = a medium (density, grip, drag, softness) + a food pattern.** Nothing else.
  - *Rejected: per-zone artificial penalties ("move slower here", "spend more energy here").*
  - *Rejected: oxygen / breathing to separate water and land animals.* Reason: abstract mechanic.
  - *Rejected: hard "water creature / land creature" flag.* Adaptation must come from the body.
- Current only in **deep** water (removed from shallows on request).
- Food per biome: meadow grass regrows on fixed spots; forest trees drop fruit; swamp insects pop up
  briefly; river plankton drifts down from upstream + algae on the shallow bed; desert rare rich oases;
  rocks moss at the foot of boulders.
- Food timers have random phases + jitter. Reason: synchronized timers made food appear in waves.
- River food was made comparable to land (it was ~11× poorer and the river stayed empty).
- Forest trunks / boulders / reeds are obstacles with meaning (block movement and/or rays).
  *Rejected earlier: random obstacles on open ground* — "they make no sense".

## Locomotion (simple physics — limbs are a visual mock)
- Genes: 2 mirrored limb **pairs** (`enabled`, `position`, `length`, `width`, `tempo`, `asym`)
  + one **axial** limb/tail (`enabled`, `rear`, `length`, `width`, `tempo`). Up to 5 limbs.
  Symmetry by default (mirrored pairs) with an `asym` gene; owner agreed symmetry speeds up evolution.
- One formula for every medium (tip speed u = length × tempo):
  - fluid thrust ∝ density · blade area · u² (short fast strokes; rear tail pushes straight);
  - ground thrust ∝ grip · muscle · mass · reach; legs must reach past the body edge, at the sides;
    soft ground needs more/wider feet; step speed limited by stride × pendulum cadence (∝ 1/√length);
  - **legs share the body's weight**: thrust grows only up to a full pair; walking power ∝ mass × speed
    plus a small upkeep per leg. (A bug where 4 legs cost double was fixed — wrong model.)
  - power = force × tip speed.
- Computed once per biome at birth/growth and cached: `maxSpeed, maxForce, turnRate, yawBias, sideDrift, power`.
- **Asymmetry:** on ground a lopsided push **pivots** the body (spins around the planted limb);
  in water it **slides it sideways** (water damps rotation). Owner's example: a fish on land flapping one
  fin spins; in water it drifts sideways. Facing (`angle`) is decoupled from velocity.
- Gait animation is driven by distance travelled (no jitter), antiphase between sides.
- Rendering: unified two-segment limbs (leg ↔ fin look from the same genes), elegant segmented tail
  with a travelling wave, **no fin at the tail tip** (removed on request).

## Deferred (decided "not now")
Predators, corpses (belong with predators), diet gene, seasons, colour from genome, tail function on land,
GPU brains (until the CPU path is the bottleneck).

## Native port
- Swift Package (Core / Render / App), not an `.xcodeproj`: plain text files merge cleanly in git
  across the two dev Macs; Xcode opens `Package.swift` directly.
- Rendering: Metal + MetalKit, instanced SDF shapes (circles/ovals, capsules, lines), biome map as a
  texture. *Rejected: SpriteKit* (node per object, slow at thousands), *Core Graphics / SwiftUI Canvas*
  (CPU, one shape at a time — same as Canvas 2D), *third-party engines* (extra deps, Metal underneath anyway).
- UI: SwiftUI, charts: Swift Charts, math: simd. No third-party libraries.
- Shaders compiled at runtime from source so `swift build` and Xcode behave the same.
- Old browser saves are not migrated; evolution starts fresh in the native version.

## Engine polish (2026-12-20)

| Decision | Why | Cost |
|---|---|---|
| Collisions run in parallel, each creature computes only its own correction from start-of-phase positions (Jacobi), then obstacles/walls fix its own position | collide was the largest serial phase (0.64 ms at 7k creatures → 0.18) | bodies separate a bit "softer" in dense crowds (no visible difference) |
| Food goes to whoever claims it first (atomic flag) | one pass, no extra sorting; the owner: "performance first, who ate first doesn't matter" | **runs are no longer bit-for-bit reproducible** with the same seed (only when two creatures touch one pellet in the same tick, but that diverges the whole run). Rejected alternative: "closest wins" (deterministic, one more pass) |
| Food system works from event lists: eaten pellets are listed by the collision phase, expiry and regrowth go through timer wheels, drifting pellets have their own list | the old code scanned all pellets and all spots every tick (0.26 ms → 0.04) | — |
| Grid counting sort runs in parallel above 8192 items (food grid) | 2× on the food grid; below that dispatch costs more than it saves | — |
| Brain forward pass with explicit SIMD8 | the compiler doesn't vectorise float sums | summation order differs from TS (tiny float differences) |
| Core built with `-enforce-exclusivity=unchecked` | removes dynamic exclusivity checks on class-stored arrays in hot loops | overlapping-access bugs are no longer caught at run time |
