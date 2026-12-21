# AGENTS.md

## Build & Run

```
odin run . -collection:engine=engine -debug          # Run main app
odin test tests -collection:engine=engine -debug     # Run tests
odin build . -collection:engine=engine -o:speed -disable-assert   # Optimized build (asserts compiled out)
odin run bench -collection:engine=engine -o:speed    # Physics benchmark
odin run bench -collection:engine=engine -o:speed -- 1k   # Single sweep stage (all | 1k | 10k | 100k)
odin run bench -collection:engine=engine -o:speed -- gpu [elements] [dispatches] [samples]  # Headless compute probe
odin run bench -collection:engine=engine -o:speed -- gpu-force [n] [ticks] [samples]  # GPU vs CPU gravity
odin run bench -collection:engine=engine -o:speed -- gpu-tree [n] [depth] [theta] [ticks] [samples]  # GPU vs CPU Barnes-Hut
odin run bench -collection:engine=engine -o:speed -- gpu-tick [n] [depth] [theta] [ticks] [samples] [octree|brute]  # whole-tick CPU vs GPU
odin run bench -collection:engine=engine -o:speed -define:PROFILE=true -- profile   # Record bench/results/trace_*.spall
```

- Requires Odin compiler (dev-2025-08+) in PATH
- Requires Vulkan SDK installed (vendor:vulkan)
- Engine packages import by subpackage name through the `engine` collection,
  e.g. `import graphic "engine:graphics/front"` or
  `import foundation "engine:foundation"`. Pass
  `-collection:engine=engine` from the repo root; `engine/` is the collection
  root.

### CPU features / AVX

By default LLVM targets generic x86-64 (SSE2 only). Adding `-microarch:native`
lets it use the host ISA (AVX2/AVX-512 here) and is worth ~1.5–4.6% on the bench:

```
odin build . -collection:engine=engine -o:speed -disable-assert -microarch:native
odin run bench -collection:engine=engine -o:speed -microarch:native
```

Use `-microarch:haswell` for a portable AVX2 build, or omit the flag for a
generic binary that runs anywhere (a `native` binary faults on older CPUs).

### Shaders

GLSL sources live in `engine/graphics/shader/` and compile to SPIR-V 1.6. Re-run
`engine/graphics/shader/build.sh` (Linux; `compilar.bat` on Windows) after editing
them. The `shader-pipeline` skill covers the full edit/rebuild workflow.

## Validation

The engine never enables layers itself. Enable `VK_LAYER_KHRONOS_validation`
externally with **Vulkan Configurator** (`vkconfig` from `vulkan-extra-tools`):
create a configuration with Best Practices on
(`khronos_validation.validate_best_practices = true`) and apply it globally, or
launch the app from vkconfig.

For headless/scripted runs (no GUI), the equivalent fallback is:

```
VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation \
VK_LAYER_SETTINGS_PATH=/path/to/vk_layer_settings.txt odin run . -collection:engine=engine -debug
```

A `vk_layer_settings.txt` enabling best practices is generated with
`vkconfig settings --generate txt --layers VK_LAYER_KHRONOS_validation`.

Package layering is checked separately, without building:

```
scripts/check_layering.sh
```

It fails if the front or `shared` package mentions `vendor:vulkan`, if the front
imports a physics package, if the backend imports `ecs`/`physics` or mentions
`graphics/front`, if the physics core imports the graphics front, or if anything
outside `engine/graphics/front` in `app/` and `engine/` imports the backend.

## Project Structure

```
.
├── main.odin                # Planet app: scene JSON loader, initial bodies, entry point
├── app/                     # Application runtime: front window/renderer, frame source, loops
├── config.json              # Simulation configuration (edit by hand)
├── bench/                   # Octree parameter sweep (results in bench/results/)
├── docs/                    # Deeper design notes (read on demand)
├── scripts/                 # check_layering.sh (front/backend dependency check)
├── engine/graphics/
│   ├── shared/              # package gfx: plain data seam (no Vulkan, ECS or GLFW)
│   ├── front/               # package graphic: camera, input, Renderer, compute proxy, ECS integration
│   ├── backend/             # package vk: window, GPU, swapchain, pipelines, frame graph, compute (no ECS)
│   ├── spirv/               # SPIR-V reflection (CPU only, no Vulkan calls)
│   ├── shader/              # GLSL sources, compiled SPIR-V + build scripts
│   └── frame_graph.json     # Frame graph structure (loaded by the backend)
├── engine/ecs/              # Entity-component-system core
├── engine/hot/              # package hot: reload watchers + gameplay .so loader
├── engine/game_api/         # Game_Context/Game_Api ABI for hot gameplay
├── engine/foundation/       # Base layer: config, arena, file I/O, timers, job pool, main loop
├── engine/physics/          # Physics components + systems
│   └── gpu/                 # package physics_gpu: GPU gravity solver, GPU tree build, stream
├── game/                    # User gameplay package (built to build/*.so)
├── tools/                   # shader_build helper
├── tests/                   # Odin test suite (+ fixtures/)
└── scenes/                  # JSON scene files
```

`engine/graphics` is split into `shared` (`gfx`), `front` (`graphic`) and `backend`
(`vk`): `front -> backend -> shared`. The top-level `app/` package is the runtime
orchestrator built on the engine: it owns the front window/renderer bootstrap,
the frame-source adapter, registers it and the optional GPU producer with the
front, and runs the fixed-step/free-running loops. `main` supplies only the
application scene/initial bodies and the entry point. The front never imports a
physics package; the backend imports no ECS/physics state. `physics/gpu` records
its GPU work through the front's compute proxy (`graphic.compute_*`) using only
the plain `gfx` handles: no physics package imports the backend or `vendor:vulkan`.
Only `engine/graphics/front` imports the backend or `vendor:vulkan`; `app/`,
`main` and the other engine packages stay backend/Vulkan-agnostic (`bench/` and
`tests/` keep the headless backend exception).

## Configuration

Simulation parameters are read from `config.json` at startup (hand-edited;
missing/invalid fields fall back to defaults).

```json
{
    "system_creation_mode": "FILE",   // "RANDOM" or "FILE"
    "num_objects": 998,               // random objects when mode = RANDOM
    "time": 1000,                     // simulation time multiplier
    "filename": "tierra.json",        // scene file when mode = FILE (in scenes/)
    "algorithm": "BRUTE_FORCE",       // solver + collision: "BRUTE_FORCE" or "OCTREE"
    "gravity_backend": "CPU",         // brute-force gravity: "CPU" or "GPU"
    "tree_rebuild_interval": 50,      // sim-seconds between octree rebuilds
    "max_depth": 48,                  // octree depth cap (clamped to MAX_DEPTH_CAP)
    "min_half_size": 0.0001,          // octree leaf cell size floor
    "worker_threads": 8,              // threads used by the parallel solver
    "auto_adjust": false,             // adaptive theta + rebuild interval
    "target_tickrate": 60,            // target physics updates/sec when auto_adjust
    "theta_min": 0.2,                 // adaptive theta lower bound
    "theta_max": 1.2,                 // adaptive theta upper bound
    "hot_reload": true,               // shaders/frame graph/config (default: ODIN_DEBUG)
    "hot_game": false                 // rebuild+swap the game/ shared library
}
```

- `theta` (Barnes-Hut opening angle, default 0.5) trades octree speed for accuracy.
- `gravity_backend` ("CPU"/"GPU") swaps the gravity solve for either algorithm;
  the GPU backend attaches to the graphics backend's device and falls back to CPU
  on failure. See `docs/gpu_physics.md`.
- `tree_rebuild_interval` (sim-seconds, default 50; 0 = rebuild every tick).
- `max_depth` (default 48, capped) and `min_half_size` (default `1e-4`) bound octree subdivision.
- `worker_threads` (default 8) sizes the pool for the parallel gravity solver.
- `auto_adjust` drives `theta` and the rebuild interval from measured cost and
  body motion; see `docs/physics.md`.
- `hot_reload` watches shaders, `frame_graph.json` and `config.json`; `hot_game`
  rebuilds `game/` into a shared library and swaps it in. See
  `docs/hot_reload.md` for the gameplay ABI and limitations.

## Deeper docs (read on demand)

- `docs/architecture.md` — top-level map: packages, runtime threads, startup and tick/frame lifecycle, backend selection, cross-thread data flow.
- `docs/ecs.md` — ECS core, physics/graphics as ECS, threading.
- `docs/physics.md` — solver, collision fold, fixed timestep, adaptive tuning, app flow.
- `docs/renderer.md` — graphics front/backend split, frame graph, reflection, ownership/error handling, visibility, Vulkan usage.
- `docs/gpu_physics.md` — compute context, timeline semaphores, GPU physics roadmap.
- `docs/benchmark.md` — bench harness, spall profiling, measured results.
- `docs/performance.md` — performance model, measured optimizations, open directions.
- `docs/hot_reload.md` — shader/frame-graph/config/gameplay reload, ABI and contract.

## Skills

Project skills under `.opencode/skills/` load on demand (only their description
is always in context): `shader-pipeline`, `physics-bench`, `verify-engine`,
`octree-tuning`.

## Tests

Run `odin test tests -collection:engine=engine -debug`. The `verify-engine` skill lists the pre-commit
checks; `octree-tuning` and `shader-pipeline` name the tests that pin each
subsystem.
