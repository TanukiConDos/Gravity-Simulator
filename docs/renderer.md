# Renderer (`engine/graphics`)

`engine/graphics` is split into three packages: `front` (package `graphic`) owns
camera, input and the frame loop; `backend` (package `vk`) owns everything that
talks to Vulkan and imports no engine state; `shared` (package `gfx`) is the
plain-data seam. The top-level `app/` package (outside the engine) orchestrates
the modules: it owns the CPU frame source (snapshot columns, seed, pick handoff)
and installs the GPU stream producer. The front owns the window and backend
lifecycle, so `app/` never imports the backend.
`engine/physics/gpu` (package `physics_gpu`) supplies the optional GPU gravity
solver and its stream. The front imports no physics; no physics package imports
the front.

```
engine/graphics/
├── shared/    package gfx       # plain data only: no Vulkan, no ECS, no GLFW
├── front/     package graphic   # camera, input, frame loop, opaque source handles
├── backend/   package vk        # window, GPU, swapchain, pipeline, frame graph, compute,
│                                # descriptors, sync, render targets, pick, present
├── spirv/                       # unchanged (CPU-only SPIR-V reflection, used by backend)
├── shader/                      # unchanged paths (Vulkan assets)
└── frame_graph.json             # unchanged path

app/frame_source.odin            # runtime frame source: CPU columns + pick handoff
engine/physics/gpu/             # package physics_gpu: GPU gravity solver, tree, stream
```

```mermaid
flowchart LR
    app["app/ (root runtime)"] --> physics["engine/physics"]
    app --> front["engine/graphics/front<br/>package graphic"]
    main --> pgpu["engine/physics/gpu<br/>package physics_gpu"]
    physics --> pgpu
    pgpu -->|"compute proxy"| front
    front -->|"compute API"| backend
    front --> shared["engine/graphics/shared<br/>package gfx"]
    backend --> shared
    backend --> spirv["spirv<br/>(reflection)"]
    backend --> foundation["foundation (profiling)"]
    pgpu --> eng["physics · ecs · foundation"]
```

Dependency rules, enforced by `scripts/check_layering.sh`:

- `app/` orchestrates: it imports the physics and graphics front packages and owns
  the frame source; the logical chain is `app -> physics -> front -> backend`.
  `main` only calls `app.run` with its scene setup.
- Only `engine/graphics/front` imports the backend or `vendor:vulkan` inside
  `app/` and `engine/`; `app/` uses the front's `Window` and `Renderer` handles.
  `bench/` and `tests/` keep the direct headless compute import.
- The front never imports `vendor:vulkan` and never imports a physics package.
- No physics package imports the backend or `vendor:vulkan`: the GPU solver
  records its work through the front's compute proxy and speaks only `gfx`
  handles.
- The backend imports no engine state (`ecs`, `physics`, or the front).
- The front holds only opaque handles (`Frame_Source_Handle`, `gfx.Stream_Handle`,
  `gfx.Compute`); `app/` and `physics_gpu` implement the first two, the front
  owns the compute context.

## Configuration and reflection

The pipeline is built from data, not from hand-written Vulkan structs, all of it
in the backend package:

- `engine/graphics/spirv/` parses the compiled SPIR-V to expose entry points, stage
  inputs/outputs, descriptor bindings and push constants. It makes no Vulkan
  calls and has unit tests (`tests/shader_reflection.odin`).
- `backend/renderer_config.odin` is the single source of truth for shaders, vertex
  streams and push descriptors. `backend/pipeline_config.odin` defines those types.
- `backend/pipeline.odin` derives shader modules, descriptor set layouts and the
  vertex input from the reflection.
- Vertex attributes are paired by declarative order: each `Vertex_Buffer_Spec`
  names a packed CPU struct whose non-`_` fields, in declaration order, consume
  the shader's input locations in ascending order. Formats are taken from
  SPIR-V; offsets and strides from the struct. A mismatch (wrong type, reordered
  field, missing input) fails at pipeline build time with a log error.
- `backend/descriptors.odin` owns the per-binding buffers and pushes them with
  `vkCmdPushDescriptorSet2`; `push_descriptors_validate` checks each configured
  binding against the shader interface.

Adding an attribute therefore means editing the GLSL interface and the CPU
struct; adding a resource means editing the GLSL interface and
`renderer_config.odin`.

Type layout follows the same split: `InstanceData`, `Vertex`,
`MAX_FRAMES_IN_FLIGHT`, the push-descriptor slots and all vertex formats live in
the backend. `UniformBufferObject` is gone; the camera arrives as
`gfx.Camera_Uniforms`. The sphere mesh is generated and uploaded by the backend
and addressed as `gfx.MESH_PRIMARY`.

## The seam (`shared/gfx`)

The shared package holds plain data only — no Vulkan types, no ECS handles, no
GLFW. Both sides may import it.

```odin
Vec3            :: [3]f32
Camera_Uniforms :: struct #align(16) { view, proj: matrix[4,4]f32 }   // 128 bytes
Mesh_Handle     :: distinct u32
MESH_PRIMARY    :: Mesh_Handle(1)
Input_State     :: struct { keys: u32, mouse_down: bool, cursor_u, cursor_v: f32,
                            fb_width, fb_height: i32, fb_valid: bool }
Pick_Request    :: struct { requested: bool, u, v: f32 }
Frame_Status    :: enum { OK, RETRY, FATAL }
Instance_Mode   :: enum { CPU, BACKEND }
Frame_Result    :: struct { picked: i32, has_pick: bool }
Draw            :: struct { mesh: Mesh_Handle, material: string,
                           positions: []Vec3, selected: []u8 }
Frame_Packet    :: struct { camera: Camera_Uniforms, draws: []Draw, pick: Pick_Request }
```

The front's engine-facing surface is defined in the front. Physics implements the
frame-source and stream callbacks and calls the compute proxy, so the dependency
is physics -> front -> backend:

```odin
Frame_Source_Handle :: distinct rawptr
Frame_Source_Ops :: struct {
    instances: proc(handle) -> (positions: []gfx.Vec3, selected: []u8, gpu_active: bool),
    pick:      proc(handle, picked: i32),
}
renderer_set_frame_source(renderer, handle: Frame_Source_Handle, ops: Frame_Source_Ops)
renderer_seed_instances(renderer, bodies: []u32, radii: []f32, selected: []u8)
renderer_set_stream_producer(renderer, handle: gfx.Stream_Handle, ops: gfx.Stream_Ops)
```

The front's compute proxy is what a GPU producer calls instead of touching the
backend (`engine/graphics/front/compute.odin`, all arguments are `gfx` handles):

```odin
renderer_compute(renderer) -> gfx.Compute     // attaches on first use, nil when unusable
compute_info / compute_timeline / compute_semaphore_value
compute_buffer_create / compute_buffer_destroy
compute_pipeline_create(c, name, shader, bindings: []u32) -> gfx.Pipeline
compute_begin(c) -> gfx.Command
compute_upload(c, cmd, host, device, bytes, write)      // barriers + copy
compute_readback(c, cmd, src, src_offset, dst, dst_offset, bytes)
compute_zero(c, cmd, buffer, offset, bytes)             // fill + compute barrier
compute_advance(c, cmd, buffer, offset, bytes, indirect)
compute_pass(c, cmd, pipeline, binds, dispatch, push, push_bytes)  // bind + push + flush + dispatch
compute_submit(c, cmd) -> u64
compute_wait(c, value)
```

The staging and barrier sequences live in the front; the Vulkan calls and flag
translation stay in `backend/compute_api.odin`. That keeps the front
`vendor:vulkan`-free and the physics module unaware of both the backend and
Vulkan.

`app/` owns the CPU columns (`app/frame_source.odin`); the front calls
`instances` once per frame and `pick` when a readback resolves. `gpu_active`
is the producer liveness signal (the runtime clears it when the physics gravity
hook is uninstalled), so the front can release the stream and fall back to the CPU
columns without importing physics.

The backend's public surface (everything else in `vk` is package-private):

```odin
window_init / window_destroy / window_should_close / window_wait_events_timeout / window_pump
backend_init(window: ^Window) -> (^Backend, bool)
backend_instances_seed(b: ^Backend, bodies: []u32, radii: []f32, selected: []u8)
backend_instance_mode(b: ^Backend) -> gfx.Instance_Mode
backend_draw(b: ^Backend, packet: ^gfx.Frame_Packet) -> (gfx.Frame_Status, gfx.Frame_Result)
backend_set_stream_producer(b: ^Backend, handle: Stream_Handle, ops: Stream_Ops)
backend_pump_stream(b: ^Backend) -> bool
backend_clear_stream(b: ^Backend)
backend_destroy(b: ^Backend)
compute_attach / compute_detach / compute_handle / compute_device_info
compute_buffer_create / compute_buffer_destroy / compute_pipeline_create
compute_start / compute_finish / compute_await / compute_barrier / compute_copy /
compute_fill_zero / compute_dispatch / compute_bind_pipeline / compute_push_constants
compute_init_headless / compute_destroy / compute_probe (bench)
```

`Stream_Handle`, `Stream_Ops`, `Instance_Stream` and `InstanceData` are the plain
stream seam and live in `shared/gfx.odin`; the backend only aliases them.

`compute_attach` opens a compute context on the backend's device (`owns_device =
false`) and returns `nil` when compute would alias the graphics queue. The front
creates it on demand from `renderer_compute` and closes it in `renderer_destroy`;
a producer borrows the handle. `compute_init_headless` is the bench/test variant
and owns its device, so the bench destroys it after the solver.

`Stream_Handle` is an opaque `rawptr`; `Stream_Ops` is the producer's dispatch
table (`claim`, `release` and `set_frame_timeline`). `backend_set_stream_producer`
also hands the frame timeline to the producer. `backend_pump_stream` asks the
registered producer for a newly published `Instance_Stream` and adopts it,
releasing the previous one with the last frame value that read it.
`Instance_Stream` is the neutral payload: buffer handles, mode/count/capacity,
body stride, the producer's timeline and value, an opaque owner token, and an
optional `verify` callback. The backend never learns who produced it.

The GPU physics package exposes the optional solver and its stream:

```odin
// engine/physics/gpu (physics_gpu): imports gfx + graphic only, no vk
Gpu_Gravity + gpu_gravity_init(compute: gfx.Compute, world, mode, capacity)
gpu_gravity_destroy / gpu_gravity_info -> gfx.Info / gpu_gravity_backend
stream_handle(solver) -> gfx.Stream_Handle
stream_ops() -> gfx.Stream_Ops
gpu_tree_dump / Tree_Leaf / RENDER_VIEW_SETS
```

`app/` implements the frame source (`Frame_Source` in `app/frame_source.odin`):
it claims the snapshot, seeds the static columns and stores the pick in
`physics.Selection_State`.

The front's public surface: `Window`, `Window_Spec`, `window_init`,
`window_destroy`, `window_should_close`, `window_wait_events_timeout`,
`window_pump`, `window_input`, `Renderer`, `renderer_init(window: ^Window,
world: ^ecs.World)`, `renderer_destroy`, `renderer_draw_frame`,
`renderer_set_frame_source`, `renderer_seed_instances`,
`renderer_set_stream_producer`, `graphic_register_systems`; the `Camera`,
`Pick_Request` (a *front* world resource with `requested`, `prev_down`, `u`, `v`),
`Window_Ref{input: ^gfx.Input_State}` and `Renderer_Ref` resources. The front
never imports a physics package, never exposes a backend type, and holds only
opaque handles. `renderer_init` creates and owns the backend for its window, so
the window and renderer are the only graphics handles the application manages.

`app/` orchestrates the packages in this order (the front owns the window and
backend; the frame source and the producer registration are the runtime's job):

```odin
window, ok := graphic.window_init(graphic.Window_Spec{title = title, width = 1280, height = 720})
renderer, ok := graphic.renderer_init(window, world)

frame_source: Frame_Source
frame_source_init(&frame_source, renderer, world)
defer frame_source_destroy(&frame_source)

graphic.graphic_register_systems(scheduler)
// GPU gravity (optional): the front owns the compute context, the runtime asks.
compute := graphic.renderer_compute(renderer)
solver, ok := physics_gpu.gpu_gravity_init(compute, world, config.algorithm, capacity)
graphic.renderer_set_stream_producer(renderer, physics_gpu.stream_handle(solver), physics_gpu.stream_ops())
physics.physics_set_gravity_solver(world, physics_gpu.gpu_gravity_backend(solver))
// loop: graphic.window_should_close / window_wait_events_timeout / window_pump
// shutdown: clear the stream (nil handle), destroy the solver, destroy the frame
// source, then the renderer (which closes the compute context and destroys the
// backend), and finally the window.
```

## Comments

Code should be self-explanatory. Comments are reserved for non-obvious Vulkan
behaviour, invariants and ordering constraints. Ownership and error handling are
covered by this document, not repeated per function.

## Ownership and lifecycle

Constructors return the created value and never hand out partial state:

```odin
buffer := buffer_init(gpu, size, usage, kind) or_return   // (T, bool)
```

- `*_init(args) -> (T, bool)` builds into a local and returns it. On any failure
  it releases what it already created before returning `false`, so the caller
  receives either a complete value or nothing.
- When more than one fallible step creates a resource, the local is released by
  its own defer until the value is complete:

  ```odin
  tmp := Thing{gpu = gpu}
  committed := false
  defer if !committed {thing_destroy(&tmp)}
  ...
  committed = true
  return tmp, true
  ```

- Public handles allocate and own their object until they return:
  `window_init(spec) -> (^Window, bool)` and
  `renderer_init(window, world) -> (^Renderer, bool)`. On failure they free it and
  return `nil`.
- `*_destroy(handle)` is idempotent and tolerates a partially initialized value;
  the owner registers `defer x_destroy(x)` after a successful init.
- `self` only appears where the resource already exists: destructors, in-place
  recreation (`swapchain_recreate`) and per-frame use (`model_bind`,
  `push_descriptors_write`, ...).

There are three long-lived handles owned by the application: `graphic.Window`,
`graphic.Renderer` and (optionally) `physics_gpu.Gpu_Gravity`, plus the runtime's
stack-local `Frame_Source`. The backend is created and owned internally by the
renderer. `app/` creates the front window first, then the renderer (which creates
the backend), the frame source and the solver, and destroys them in reverse: clear
the GPU stream (which releases the held set), destroy the solver, destroy the
frame source (which clears the front's source and frees its columns), destroy the
front `Renderer` (which closes the compute context it attached on demand and
destroys the backend), and finally the front `Window`. The renderer holds a
window pointer, a backend pointer and three *opaque* handles (frame source,
stream producer, compute context); it never holds a swapchain, fence or physics
type. The backend holds no world, pool or snapshot; `app/` owns the frame source
and physics owns the simulation state.

## Error handling

| Helper | Use | Behaviour |
|---|---|---|
| `vk_check` | Creation/allocation the caller can abort on (instance, device, swapchain, buffers, pipelines, pools) | Logs and returns `false`, so it propagates with `or_return` |
| `vk_assert` | Secondary/internal creation (image views, semaphores, fences, shader modules, command buffers) and calls that only fail on API misuse (bind, map, query, sync) | Panics in debug, logs in release; no recovery path |
| `assert` | Pure CPU invariants and programming errors | Removed with `-disable-assert` |

- **Never put a side-effecting call inside `assert(...)`.** With
  `-disable-assert` the whole expression is removed. Assign first, then assert:
  `created := f(); assert(created, "...")`.
- `or_return` propagates `(T, bool)` results and works in assignments to
  variables, fields and array elements.
- Across the seam, failure is a `gfx.Frame_Status`: `FATAL` aborts the render
  phase, `RETRY` asks for another attempt without consuming state.

## Visibility

Each package exposes only its handles and their lifecycle/draw procedures:

- Backend: `Window` + `window_init/destroy/should_close` /
  `wait_events_timeout/pump`; `Backend` + `backend_init/destroy/draw`,
  `backend_instances_seed`, `backend_instance_mode`, the instance-stream API
  (`backend_set_stream_producer`, `backend_pump_stream`, `backend_clear_stream`);
  the compute context API (`compute_attach/detach`, the neutral `compute_*`
  primitives) and the headless variants.
- Front: `Window` + `window_init/destroy/should_close/wait_events_timeout/pump/input`;
  `Renderer` + `renderer_init/destroy/draw_frame`, `renderer_set_frame_source`,
  `renderer_seed_instances`, `renderer_set_stream_producer`, `renderer_compute`,
  the `compute_*` proxy and `graphic_register_systems`.
- Physics: `physics_gpu.Gpu_Gravity`, `stream_handle`/`stream_ops` and the solver
  functions. The frame source is `app/`'s `Frame_Source`
  (`app/frame_source.odin`).
- Everything else is marked `@(private)`. Odin's `@(private)` is package-scoped:
  visible across the package's files, hidden from importers.

## As an ECS system

`graphic_register_systems` adds the `RENDER`-phase systems `graphic.input` (which
mutates the `Camera` resource) and `graphic.render`. The latter looks the
renderer up through a `Renderer_Ref` world resource and calls
`renderer_draw_frame`; the system returns its result, so a fatal Vulkan error
aborts the phase and the graphics thread shuts down. `app/` owns the renderer and
calls `renderer_destroy`, which clears the ref. The front keeps a world
back-reference only for its own resources (`Camera`, the input snapshot and
`Pick_Request`); the snapshot claim and the pick handoff live in `app/`'s
`Frame_Source`.

## Front frame flow

The front does no Vulkan work and keeps no simulation state: one backend handle,
the world (for camera/input resources), the camera resource, the pick resource and
two opaque handles (frame source + stream producer).

```mermaid
flowchart TD
    input(["graphic.input"]) --> snap["read Input_State snapshot"]
    snap --> cam["update Camera + aspect<br/>from fb_width / fb_height"]
    cam --> edge["left-click edge → Pick_Request"]
    edge --> draw(["graphic.render → renderer_draw_frame()"])
    draw --> source{"frame source registered?"}
    source -->|"yes"| data["frame_ops.instances()<br/>positions / selected / gpu_active"]
    data --> active{"gpu_active?"}
    active -->|"yes"| pump["backend_pump_stream<br/>(producer claim / release)"]
    active -->|"no"| clear["backend_clear_stream"]
    pump --> mode{"backend_instance_mode?"}
    clear --> mode
    mode -->|".CPU"| columns["use the source columns"]
    mode -->|".BACKEND"| skip["skip the CPU columns"]
    columns --> packet
    skip --> packet["build Frame_Packet<br/>one draw: MESH_PRIMARY, \"main\""]
    source -->|"no"| packet
    packet --> call["backend_draw(packet)"]
    call --> status{"Frame_Status"}
    status -->|"OK"| apply["frame_ops.pick(picked)<br/>clear the pick request"]
    status -->|"RETRY"| keep["keep pick request"]
    status -->|"FATAL"| fail(["return false"])
    apply --> done(["return"])
    keep --> done
```

## Backend frame flow

`backend_draw` is the old `renderer_draw_frame`, minus the front's bookkeeping.

```mermaid
flowchart TD
    draw(["backend_draw(packet)"]) --> resize{"framebuffer_resized?"}
    resize -->|"yes"| recreate["recreate swapchain<br/>(+ pipelines only if formats changed)"]
    recreate --> retry(["return RETRY<br/>(no frame slot consumed)"])
    resize -->|"no"| ready["resolve completed pick slots"]
    ready --> wait["wait frame fence"] --> acquire["acquire next image"]
    acquire --> outofdate{"OUT_OF_DATE?"}
    outofdate -->|"yes"| recreate
    outofdate -->|"no"| direct{"stream set by the caller?"}

    direct -->|"yes"| pack["instance_pack compute dispatch<br/>from the stream's buffers"]
    direct -->|"no"| upload["upload instance columns<br/>positions / selected, 16 B per instance"]
    pack --> fg
    upload --> fg["frame_graph_execute<br/>main, + pick_copy when requested"]
    fg --> submit["submit: wait stream timeline value,<br/>signal frame timeline"]
    submit --> present["present"]
    present --> next["current_frame++"]
    next --> result(["return OK, Frame_Result"])
```

- The front pumps the registered producer through its opaque handle; the backend
  dispatches the producer's `Stream_Ops` (`claim`/`release`) and never learns what
  the handle means. A `.RETRY` frame (resize, out-of-date) does not consume the
  pick request; only the front clears it, and only after `.OK`.
- Pick resolution returns `Frame_Result` instead of writing physics.
- Camera aspect is no longer recomputed on swapchain recreation; the input system
  keeps it in sync from the framebuffer snapshot.
- The main pass draws exactly the number of instances updated this frame; drawing
  more would reuse stale instance-buffer slots. In direct mode, pool-indexed
  columns (`bodies`, `radii`, `selected`) are bound over the whole entity budget
  while the live list is bound to the live count, because octree bodies are
  pool-indexed. The optional stream `verify` hook runs once after the slot's frame
  fence (the previous user of the slot completed) and before the slot is
  re-recorded; the backend supplies the mapped buffer and the stream owner
  supplies the reference.
- The front's `graphic.input` → `graphic.render` ECS dependency is explicit, so
  rendering sees the camera updated this frame regardless of registration order.

## Frame graph

`engine/graphics/frame_graph.json` (path unchanged) owns the frame's structure; the
backend binds each pass name to a recording proc (`_backend_record_pass`).
`backend/frame_graph.odin` culls disabled/unused passes, topologically sorts the
rest and emits the layout barriers from each resource's usage.

- Resources are sorted by name at load, so execution and barrier order are
  deterministic regardless of map iteration order.
- Validation requires exactly one writer per resource and every dependency edge
  to exist.
- Transient extent checks compare against the target owned by the current frame,
  not shared resolved state, so a resize cannot leave another in-flight frame with
  stale extents.
- `image_barrier` is the single authority for image layout transitions.

```mermaid
flowchart LR
    camera["camera<br/>(uniform buffer)"] -->|"set 0"| main
    main["pass: main<br/>pipeline main"] -->|"color"| swapchain["swapchain<br/>final: present_src"]
    main -->|"MRT R32_UINT"| pick_id["pick_id<br/>(transient)"]
    main -->|"depth"| depth["depth<br/>(external)"]
    pick_id -->|"transfer_read"| pick_copy["pass: pick_copy<br/>optional, enabled on click"]
    pick_copy -->|"transfer_write"| pick_readback["pick_readback<br/>(buffer)"]
```

## Picking

The pick ID is the main pass's second color output (MRT, 1-based; zero means
"nothing hit"). On a left-click edge the `pick_copy` transfer pass copies one
pixel into a per-frame readback buffer; the backend resolves it into
`Frame_Result`, the front calls the frame source's `pick` callback, and the
runtime's `Frame_Source` hands the index to the physics thread through the atomic
`Selection_State`. Readback resolution is non-blocking: it only resolves slots
whose frame fence has already signalled, so a click is normally applied a frame
later without stalling.

```mermaid
sequenceDiagram
    autonumber
    participant M as main thread
    participant I as graphic.input + front
    participant B as backend (graphics thread)
    participant FG as frame graph
    participant PR as main Frame_Source
    participant P as physics.select (physics thread)

    M->>I: Input_State snapshot (cursor u,v, mouse edge)
    I->>I: left-click edge → Pick_Request{requested, u, v}
    I->>B: Frame_Packet.pick
    B->>FG: enable pick_copy, map (u,v) → pixel
    FG->>FG: main writes 1-based instance id to pick_id
    FG->>FG: pick_copy: image → pick_readback
    Note over B: the copy rides the frame, resolved once its fence signals
    B->>I: Frame_Result{picked, has_pick}
    I->>PR: frame_ops.pick(picked)
    PR->>P: Selection_State.picked = id − 1 (one atomic store)
    P->>P: atomic_exchange, apply to Selected
```

## Input and the main thread

GLFW is not thread-safe, and its input/framebuffer queries must run on the thread
that processes events. The **main** thread owns the window through the backend:
it blocks in `window_wait_events_timeout`, then calls `window_pump`, which queries
GLFW for the key bitmask, the left-button state, the normalised cursor position
and the framebuffer size, and publishes them as an atomic `gfx.Input_State`
snapshot on the backend's `Window`. The `RENDER` phase never calls GLFW:
`graphic.input` reads the snapshot to move and rotate the camera and to turn a
left-click edge into its `Pick_Request` resource, and the backend's
`_backend_recreate_if_possible`/`_choose_swap_extent` take the cached
framebuffer size from the snapshot instead of asking GLFW. Input latency is
bounded by the event-wait timeout, the same effective polling rate as a direct
query; the blocking wait is used because a tight `glfwPollEvents` loop spins the
compositor/decoration event machinery at full speed.

- Snapshot fields are individually atomic; a cross-field tear can only mix two
  adjacent pumps. `fb_valid` is published last so seeing `true` guarantees a
  complete framebuffer size, and the resize signal is re-set after publishing a
  new size so swapchain recreation never reads a stale size.
- The window stays resizable: on Wayland GLFW advertises min == max for a
  non-resizable window, and tiling compositors then float it and refuse resizes.

## Vulkan usage

- API 1.4 core, no extension fallbacks: dynamic rendering, synchronization2,
  push descriptors (`vkCmdPushDescriptorSet2`), `vkCmdBindIndexBuffer2`,
  negative viewport height, one fence per frame in flight, FIFO present mode
  (vsync).
- Depth targets are per frame in flight so overlapping frames never write one
  depth image concurrently. Acquire semaphores are per frame, while render-finished
  semaphores and `images_in_flight` bookkeeping are per swapchain image to avoid
  binary semaphore reuse hazards; `images_in_flight` only aliases frame fences and
  is not destroyed separately. FIFO is required by the spec and avoids the
  mailbox/immediate path uncapping the graphics thread.
- Host-visible buffers are persistently mapped from `HOST_COHERENT` memory, so
  host writes need no explicit flush. Backend memory is a first-fit block
  suballocator per memory kind; host-visible allocations prefer `HOST_CACHED`
  because readbacks from uncached mapped memory become PCIe accesses that dominate
  transfer. Images use dedicated allocations matching their memory requirement;
  memory-type selection prefers a type matching `preferred` when one also
  satisfies `required`.
- Debug builds route validation/best-practice output through a debug-utils
  messenger into the engine logger (messenger creation failure is non-fatal); the
  engine never enables layers itself (see Validation in `AGENTS.md`).
- The runtime-opened Vulkan loader is kept for process lifetime because its
  function tables stay in use until the last instance/device is destroyed. Its
  lazy loading is mutex-guarded across concurrent headless device creation; a
  failed attempt can be retried.
- `engine/graphics/spirv` imports `vendor:vulkan` only for enums and makes no
  Vulkan calls.

## Compute

`backend/compute.odin` exposes the `Compute` handle: a device (headless, or the
backend's, borrowed by the context `compute_attach` opens), a command pool for the
compute queue, a timeline semaphore, a ring of submission slots and the producer
pipelines registered through `compute_pipeline_create`.
`compute_begin`/`compute_submit`/`compute_wait` drive one slot at a time; a slot
is safe to record again once its previous timeline value completed.
`backend/compute_api.odin` is the neutral layer the front proxies: it accepts
`gfx` handles and enums, and owns every Vulkan type and flag translation.
`docs/gpu_physics.md` covers how the physics solver uses this.

- `backend/sync.odin` holds the primitives: the timeline semaphore (host wait with
  `vkWaitSemaphores`, device wait/signal through `SemaphoreSubmitInfo`), buffer
  memory barriers and timestamp query pools.
- Compute pipelines are built like graphics ones: `Compute_Config` names one
  compute shader and reflection supplies descriptor set layouts, the workgroup
  size (`LocalSize`/`LocalSizeId`) and push constant ranges.
  `pipeline_registry_add_compute` registers it; buffers move between passes
  through buffer barriers, not image barriers.
- Storage buffers are pushed with `vkCmdPushDescriptorSet2` like everything
  else. `Push_Binding_Spec.external` bindings own no buffer; the caller supplies
  one per submission with `push_descriptors_bind_buffer`.
- Compute work is not part of `frame_graph.json`: it is submitted by the compute
  side and ordered with the timeline semaphore. When a render pass consumes
  GPU-produced buffers (M5's instance pack, recorded before the graph's passes),
  the wait lives in the frame submission, not inside the graph: the graph stays a
  render-pass scheduler.
- Queue selection prefers a dedicated compute family, else a second queue from
  the graphics family, else aliases the graphics queue. `compute_attach` refuses
  to alias because graphics and compute would share one queue across two threads;
  when a single-queue family is aliased, host-side submissions from the two
  threads must not overlap. Compute submission is serialised by a `submit_mutex`
  (`compute_begin` through `compute_submit`) because the physics scheduler may run
  a solver's `finish` on a job worker (`.ANY`), so slot reservation and timeline
  advance must be atomic. Submission is not pinned to one thread; one context per
  independent producer remains the model.
- `gfx.Pipeline` is context-local: only the context that created it may record it.
  `Sharing.RENDER` makes a buffer CONCURRENT across the graphics and compute
  families when they differ and the context borrows the renderer's device.
  Host-visible `gfx.Buffer`s stay persistently mapped for their lifetime (`mapped`
  is producer-facing).
- Compute submission ring slots are independent of render frames in flight, but
  push-descriptor state is sized for the larger of the two; every slot needs write
  descriptors because external bindings can flush from any slot. Unused descriptor
  set indices between used ones get empty set layouts so set indices stay stable.
- `engine/physics/gpu/gpu_physics.odin` is the first consumer: the `Gpu_Gravity`
  backend packs body SSBOs, dispatches `physics_brute.comp` (all-pairs) or
  `physics_tree.comp` (Barnes-Hut over the tree `tree_build.comp` builds on the
  GPU, `gpu_tree.odin` and `gpu_tree_build.odin`), reads velocities and contacts
  back and installs itself as `physics`'s gravity solver. The hook is split into a
  non-blocking `submit` and an idempotent `finish`, so the solve stays in flight
  until a consumer needs it. `gpu_gravity_init` takes the `gfx.Compute` handle the
  front returns; the bench and tests pass a headless context's handle. The package
  imports `physics`/`ecs`/`graphic`/`gfx`; the backend does not import it. `main` calls
  `graphic.renderer_set_stream_producer(renderer, physics_gpu.stream_handle(solver),
  physics_gpu.stream_ops())`: the front forwards the opaque handle and ops to the
  backend, which hands the producer the frame timeline. The front pumps the
  producer each frame, and the backend's one-shot debug hook asks the producer to
  verify the packed instances against its snapshot.
- `gpu_init_headless` takes `vkGetInstanceProcAddr` from the loader loaded at
  runtime (`vulkan_loader.odin`); the windowed path keeps GLFW's wrapper.

## Validation and layering

The engine never enables layers itself. Validation is enabled externally with
Vulkan Configurator (`vkconfig`) or `VK_INSTANCE_LAYERS` plus
`VK_LAYER_SETTINGS_PATH` for headless runs; see Validation in `AGENTS.md`.

Layering is checked by `scripts/check_layering.sh`, which fails if the front or
shared package mentions `vendor:vulkan`, if the front imports a physics package,
if the backend imports `ecs`/`physics` or mentions `graphics/front`, if any
physics package imports the backend or `vendor:vulkan`, or if anything outside
`engine/graphics/front` in `app/` and `engine/` imports the backend:

```
rg -n "vendor:vulkan" engine/graphics/front engine/graphics/shared
rg -n '^import .*"engine:physics' engine/graphics/front
rg -n '^import .*"engine:graphics/backend' -g '!engine/graphics/front/**' -g '!bench/**' -g '!tests/**' .
rg -n '^import .*"vendor:vulkan' app main.odin
rg -n '^import .*"engine:graphics/backend' engine/physics engine/physics/gpu
rg -n "vendor:vulkan" engine/physics engine/physics/gpu
rg -n '^import .*"engine:(ecs|physics)' engine/graphics/backend
rg -n "engine:graphics/front" engine/graphics/backend
rg -n "package graphic" engine/graphics/backend
rg -n '^import .*"(engine:app|app|\.\./app)' engine
```

Bench and tests import `engine/graphics/backend` as `vk` to open the headless
compute context (`compute_init_headless`, `compute_handle`, `compute_destroy`)
and `engine/physics/gpu` as `physics_gpu` for the solver (`gpu_gravity_*`,
`Tree_Leaf`, `RENDER_VIEW_SETS`); the front is `graphic`.
