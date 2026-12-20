# Evolution

Native macOS simulation of open-ended evolution (Swift + Metal). Creatures with neural-network
brains and DNA live in a world of seven biomes — meadow, forest, swamp, shallow and deep water
(river, lakes, streams), desert, rocks — and adapt to them on their own: no templates, no
artificial penalties, every trait has a price.

- **Core** — the simulation (structure-of-arrays, multithreaded, ~1 ms per tick for thousands of creatures)
- **Render** — Metal renderer: the whole world as instanced SDF shapes in one draw call
- **App** — SwiftUI app: panel with charts, minimap, in-game handbook (key `I`), save/load
- **Headless** — command-line runs for measurements

## Run

Requires macOS 15+ and Xcode 16+ (works on Intel and Apple Silicon).

```sh
swift run -c release Evolution        # the app
swift run -c release Headless 3000    # headless: 3000 ticks, prints stats
```

Or open `Package.swift` in Xcode and run the `Evolution` scheme.

Controls: drag / WASD — move · wheel / pinch — zoom · Space — pause · T — turbo · `[` `]` — speed ·
R — rays · H — panel · M — minimap · I — handbook.

## Docs

- `AGENTS.md` — orientation for contributors and AI assistants
- `docs/ARCHITECTURE.md` — modules, data layout, tick phases, performance notes
- `docs/DECISIONS.md` — design decisions and rejected ideas
- `docs/IDEAS.md` — ideas and analysis (in Russian)
