---
name: Verify Engine
description: Use before committing or finishing a change in Gravity-Simulator to run tests and check engine-specific invariants.
---

# Verify the engine

## Always

```
odin test tests -collection:engine=engine -debug                     # ECS, physics and SPIR-V reflection
odin build . -collection:engine=engine -o:speed -disable-assert      # catches issues only hidden by debug asserts
scripts/check_layering.sh                  # front/backend/shared dependency rules
```

If you edited anything under `engine/graphics/shader/`, recompile the shaders
first — see the `shader-pipeline` skill.

`scripts/check_layering.sh` runs the package boundary checks:

```
rg -n "vendor:vulkan" engine/graphics/front engine/graphics/shared   # must be empty
rg -n '^import .*"engine:physics' engine/graphics/front             # must be empty
rg -n '^import .*"engine:graphics/backend' -g '!engine/graphics/front/**' -g '!bench/**' -g '!tests/**' .  # must be empty
rg -n '^import .*"vendor:vulkan' app main.odin                      # must be empty
rg -n '^import .*"engine:graphics/backend' engine/physics engine/physics/gpu  # must be empty
rg -n "vendor:vulkan" engine/physics engine/physics/gpu              # must be empty
rg -n '^import .*"engine:(ecs|physics)' engine/graphics/backend      # must be empty
rg -n "engine:graphics/front" engine/graphics/backend                # must be empty
rg -n "package graphic" engine/graphics/backend                     # must be empty
rg -n '^import .*"(engine:app|app|\.\./app)' engine                 # must be empty
```

The front (`graphic`) never imports `vendor:vulkan` and never imports a physics
package: it holds opaque handles (`Frame_Source_Handle`, `gfx.Stream_Handle`,
`gfx.Compute`). It owns the window and backend lifecycle behind `graphic.Window`
and `graphic.Renderer`, so only the front imports `engine:graphics/backend` in
`app/` and `engine/` (`bench/` and `tests/` keep the headless backend exception).
The top-level `app/` package orchestrates: it owns the frame source
(`app/frame_source.odin`) and registers it and the optional GPU producer with the
front; `main` only supplies the scene/setup. `physics/gpu` records GPU work
through the front's compute proxy (`graphic.compute_*`) and speaks only `gfx`
handles, so physics never imports the backend or Vulkan. The backend (`vk`)
imports no `ecs`/`physics` state and never imports the front. `shared` (`gfx`) is
plain data and imports neither Vulkan nor ECS.

## Engine invariants to respect

- **Never put a side-effecting call inside `assert(...)`.** With
  `-disable-assert` the whole expression is removed. Assign first:
  `created := f(); assert(created, "...")`.
- **Error helpers**: `vk_check` for creation the caller can abort on (propagates
  `(T, bool)` with `or_return`); `vk_assert` for internal/secondary creation and
  API-misuse-only calls; `assert` for pure CPU invariants.
- **Ownership**: `*_init(args) -> (T, bool)` returns a complete value or nothing,
  releasing partial state on failure. `*_destroy` is idempotent and tolerates a
  partially initialized value.
- **Determinism**: collision pairs are sorted before the serial narrow phase;
  octree gravity is bit-identical with collision folded in. Keep it that way.
- **Config**: `config.json` fields fall back to defaults when missing or invalid;
  don't make a field mandatory by accident.
- **Visibility**: the engine packages expose only handles and their
  lifecycle/draw procedures; everything else is `@(private)`.
- **Layering**: the top-level `app/` package orchestrates
  (`app -> physics -> front -> backend`); `main` only supplies the scene/setup.
  `app/` owns the frame source and registers it plus the optional GPU producer
  with the front. Only `engine/graphics/front` imports the backend in `app/` and
  `engine/`; the front never imports a physics package or `vendor:vulkan`; the
  backend imports no `ecs`/`physics` and never imports the front; physics imports
  neither the backend nor `vendor:vulkan` (it calls `graphic.compute_*`).

## Don't commit

`bench/results/`, `perf.data*`, `*.spall` and the built `Gravity-Simulator`
binary are gitignored. Don't force-add them.
