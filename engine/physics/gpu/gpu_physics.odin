package physics_gpu

import graphic "engine:graphics/front"
import gfx "engine:graphics/shared"
import physics "engine:physics"
import ecs "engine:ecs"
import found "engine:foundation"
import "core:log"
import "core:sync"

@(private)
GPU_GRAVITY_BRUTE_SHADER :: "physics_brute"

// Must match physics_brute.comp local_size_x.
@(private)
GPU_GRAVITY_BRUTE_WORKGROUP :: 256

RENDER_VIEW_SETS :: 3

Render_Set_State :: enum(u32) {
	FREE,
	WRITING,
	PUBLISHED,
	READING,
}

@(private)
Gpu_Render_Set :: struct {
	bodies_device:   gfx.Buffer,
	radii_device:    gfx.Buffer,
	selected_device: gfx.Buffer,
	live_device:     gfx.Buffer,
	state:           u32,
	release_value:   u64,
	published_value: u64,
	published_count: u32,
}

@(private)
Gpu_Body_Record :: [4]f32 // position.xyz, mass
@(private)
Gpu_Velocity_Record :: [4]f32 // velocity.xyz, unused

@(private)
Gpu_Force_Push :: struct {
	body_count: u32,
	dt:         f32,
}

@(private)
GPU_BRUTE_BINDINGS :: []u32 {0, 1}

Gpu_Gravity :: struct {
	compute:     gfx.Compute,
	mode:        found.Algorithm,
	pipeline:    gfx.Pipeline,
	capacity:          int,
	bodies_host:       gfx.Buffer,
	bodies_device:     gfx.Buffer,
	radii_device:      gfx.Buffer,
	velocities_host:   gfx.Buffer,
	velocities_device: gfx.Buffer,
	radii_host:    gfx.Buffer,
	selected_host: gfx.Buffer,
	live_host:     gfx.Buffer,
	render_sets: [RENDER_VIEW_SETS]Gpu_Render_Set,
	render_ready: bool,
	render_mode:  u32,
	published_set: int,
	frame_semaphore: gfx.Semaphore,
	pending:       bool,
	pending_value: u64,
	shader_reload_requested: u32,
	tree: Gpu_Tree,
	world:      ^ecs.World,
	verified:   bool,
	verify_positions: [dynamic]physics.Vec3,
	verify_selected:  [dynamic]u8,
}

gpu_gravity_init :: proc(
	compute: gfx.Compute,
	world: ^ecs.World,
	mode: found.Algorithm,
	capacity: int,
) -> (
	result: ^Gpu_Gravity,
	ok: bool,
) {
	if compute == nil {
		log.warnf("[GPU PHYSICS] No compute context available")
		return nil, false
	}

	self := new(Gpu_Gravity)
	committed := false
	defer if !committed {gpu_gravity_destroy(self)}

	self.mode = mode
	self.world = world
	self.compute = compute
	_gpu_gravity_open(self) or_return
	if capacity > 0 {_gpu_gravity_reserve(self, capacity) or_return}
	if world != nil {
		self.verify_positions = make([dynamic]physics.Vec3, capacity)
		self.verify_selected = make([dynamic]u8, capacity)
	}

	log.infof("[GPU PHYSICS] %v solver ready on %s", mode, gpu_gravity_info(self).device_name)
	committed = true
	return self, true
}

gpu_gravity_destroy :: proc(self: ^Gpu_Gravity) {
	if self == nil {return}
	delete(self.verify_positions)
	delete(self.verify_selected)
	_gpu_gravity_release_buffers(self)
	free(self)
}

gpu_gravity_info :: proc(self: ^Gpu_Gravity) -> gfx.Info {
	if self == nil {return {}}
	return graphic.compute_info(self.compute)
}

Gpu_Render_View :: struct {
	bodies:    gfx.Buffer,
	radii:     gfx.Buffer,
	selected:  gfx.Buffer,
	live:      gfx.Buffer,
	mode:      u32,
	count:     int,
	capacity:  int,
	set:       u32,
	value:     u64,
	semaphore: gfx.Semaphore,
}

gpu_gravity_instance_stream :: proc(self: ^Gpu_Gravity, view: Gpu_Render_View) -> gfx.Instance_Stream {
	return gfx.Instance_Stream {
		bodies      = view.bodies,
		radii       = view.radii,
		selected    = view.selected,
		live        = view.live,
		mode        = view.mode,
		count       = view.count,
		capacity    = view.capacity,
		body_stride = size_of(Gpu_Body_Record),
		semaphore   = view.semaphore,
		value       = view.value,
		set         = view.set,
		verify      = _gpu_verify_instances,
		verify_user = self,
	}
}

@(private)
_gpu_verify_instances :: proc(user: rawptr, frame: u32, instances: [^]gfx.InstanceData, count: int) {
	when ODIN_DEBUG {
		self := cast(^Gpu_Gravity)user
		if self == nil || self.verified || self.world == nil || count == 0 {return}
		self.verified = true

		max_count := min(len(self.verify_positions), count)
		ref_count := physics.physics_snapshot_read(
			physics.physics_snapshot(self.world),
			raw_data(self.verify_positions),
			raw_data(self.verify_selected),
			max_count,
		)

		mismatches := 0
		sampled := min(count, 64)
		for i in 0 ..< sampled {
			p := instances[i].position
			if p.x != p.x || p.y != p.y || p.z != p.z {mismatches += 1}
			if p.x * p.x + p.y * p.y + p.z * p.z > 1e12 {mismatches += 1}
			r := instances[i].radius
			if r != r || r <= 0 || r > 1e12 {mismatches += 1}
			if ref_count == count && i < ref_count {
				want_selected := self.verify_selected[i] > 0 ? i32(1) : i32(0)
				if instances[i].selected != want_selected {mismatches += 1}
			}
		}
		if mismatches == 0 {
			log.infof(
				"[RENDER] Direct instances verified against the snapshot: %d of %d sampled (%d bodies)",
				sampled,
				count,
				ref_count,
			)
		} else {
			log.errorf("[RENDER] Direct instance mismatch: %d of %d sampled", mismatches, sampled)
		}
	}
}

stream_handle :: proc(self: ^Gpu_Gravity) -> gfx.Stream_Handle {
	return gfx.Stream_Handle(rawptr(self))
}

stream_ops :: proc() -> gfx.Stream_Ops {
	return gfx.Stream_Ops {
		claim = _stream_claim,
		release = _stream_release,
		set_frame_timeline = _stream_set_frame_timeline,
	}
}

@(private)
_stream_set_frame_timeline :: proc(handle: gfx.Stream_Handle, semaphore: gfx.Semaphore) {
	self := cast(^Gpu_Gravity)rawptr(handle)
	gpu_gravity_set_frame_timeline(self, semaphore)
}

@(private)
_stream_claim :: proc(handle: gfx.Stream_Handle) -> (stream: gfx.Instance_Stream, ok: bool) {
	self := cast(^Gpu_Gravity)rawptr(handle)
	view, claimed := gpu_gravity_render_view(self)
	if !claimed {return {}, false}
	return gpu_gravity_instance_stream(self, view), true
}

@(private)
_stream_release :: proc(handle: gfx.Stream_Handle, stream: gfx.Instance_Stream, frame_value: u64) {
	self := cast(^Gpu_Gravity)rawptr(handle)
	gpu_gravity_release_render_view(self, Gpu_Render_View{set = stream.set, value = stream.value}, frame_value)
}

gpu_gravity_set_frame_timeline :: proc(self: ^Gpu_Gravity, semaphore: gfx.Semaphore) {
	if self == nil {return}
	self.frame_semaphore = semaphore
}

gpu_gravity_solve_timeline :: proc(self: ^Gpu_Gravity) -> gfx.Semaphore {
	if self == nil {return 0}
	return graphic.compute_timeline(self.compute)
}

gpu_gravity_render_view :: proc(self: ^Gpu_Gravity) -> (view: Gpu_Render_View, ok: bool) {
	if self == nil || !self.render_ready {return {}, false}
	for i in 0 ..< RENDER_VIEW_SETS {
		set := &self.render_sets[i]
		expected := u32(Render_Set_State.PUBLISHED)
		_, claimed := sync.atomic_compare_exchange_strong(
			&set.state,
			expected,
			u32(Render_Set_State.READING),
		)
		if !claimed {continue}
		return Gpu_Render_View {
			bodies = set.bodies_device,
			radii = set.radii_device,
			selected = set.selected_device,
			live = set.live_device,
			mode = self.render_mode,
			count = int(sync.atomic_load(&set.published_count)),
			capacity = self.capacity,
			set = u32(i),
			value = sync.atomic_load(&set.published_value),
			semaphore = graphic.compute_timeline(self.compute),
		}, true
	}
	return {}, false
}

gpu_gravity_release_render_view :: proc(self: ^Gpu_Gravity, view: Gpu_Render_View, frame_value: u64) {
	if self == nil {return}
	if int(view.set) < 0 || int(view.set) >= RENDER_VIEW_SETS {return}
	set := &self.render_sets[view.set]
	when ODIN_DEBUG {
		assert(
			sync.atomic_load(&set.state) == u32(Render_Set_State.READING),
			"released a render set the caller does not hold",
		)
	}
	sync.atomic_store(&set.release_value, frame_value)
	sync.atomic_store(&set.state, u32(Render_Set_State.FREE))
}

gpu_gravity_render_set_state :: proc(self: ^Gpu_Gravity, index: int) -> Render_Set_State {
	assert(index >= 0 && index < RENDER_VIEW_SETS, "render set index out of range")
	return Render_Set_State(sync.atomic_load(&self.render_sets[index].state))
}

@(private)
_render_set_released :: proc(self: ^Gpu_Gravity, set: ^Gpu_Render_Set) -> bool {
	release := sync.atomic_load(&set.release_value)
	if release == 0 || self.frame_semaphore == 0 {return true}
	return graphic.compute_semaphore_value(self.compute, self.frame_semaphore) >= release
}

@(private)
_render_set_acquire :: proc(self: ^Gpu_Gravity) -> int {
	for i in 0 ..< RENDER_VIEW_SETS {
		set := &self.render_sets[i]
		if !_render_set_released(self, set) {continue}
		expected := u32(Render_Set_State.FREE)
		_, ok := sync.atomic_compare_exchange_strong(
			&set.state,
			expected,
			u32(Render_Set_State.WRITING),
		)
		if !ok {continue}
		when ODIN_DEBUG {
			assert(
				_render_set_released(self, set),
				"acquired a render set whose release value is unsignalled",
			)
		}
		return i
	}
	return -1
}

@(private)
_render_set_publish :: proc(self: ^Gpu_Gravity, set_index: int, count: int, value: u64) {
	set := &self.render_sets[set_index]
	sync.atomic_store(&set.published_count, u32(count))
	sync.atomic_store(&set.published_value, value)
	sync.atomic_store(&set.state, u32(Render_Set_State.PUBLISHED))

	old := self.published_set
	self.published_set = set_index
	if old >= 0 && old != set_index {
		expected := u32(Render_Set_State.PUBLISHED)
		sync.atomic_compare_exchange_strong(
			&self.render_sets[old].state,
			expected,
			u32(Render_Set_State.FREE),
		)
	}
}

gpu_gravity_backend :: proc(self: ^Gpu_Gravity) -> physics.Gravity_Solver {
	solver := physics.Gravity_Solver {
		user                = self,
		submit              = _gpu_gravity_submit,
		finish              = _gpu_gravity_finish,
		finish_at_collision = self.mode == .OCTREE,
	}
	if self.mode == .OCTREE {solver.build_tree = _gpu_gravity_build_tree}
	return solver
}

@(private)
_gpu_gravity_open :: proc(self: ^Gpu_Gravity) -> bool {
	committed := false
	defer if !committed {_gpu_gravity_release_buffers(self)}

	name: string
	shader: string
	bindings: []u32
	switch self.mode {
	case .BRUTE_FORCE:
		name = "physics_brute"
		shader = GPU_GRAVITY_BRUTE_SHADER
		bindings = GPU_BRUTE_BINDINGS
	case .OCTREE:
		name = "physics_tree"
		shader = GPU_TREE_SHADER
		bindings = GPU_TREE_BINDINGS
	}

	pipeline, built := graphic.compute_pipeline_create(self.compute, name, shader, bindings)
	if !built {return false}
	self.pipeline = pipeline
	if self.mode == .OCTREE && !_gpu_tree_build_open(self) {return false}
	self.published_set = -1

	committed = true
	return true
}

@(private)
_gpu_gravity_release_buffers :: proc(self: ^Gpu_Gravity) {
	graphic.compute_buffer_destroy(self.compute, &self.bodies_host)
	graphic.compute_buffer_destroy(self.compute, &self.bodies_device)
	graphic.compute_buffer_destroy(self.compute, &self.radii_device)
	graphic.compute_buffer_destroy(self.compute, &self.velocities_host)
	graphic.compute_buffer_destroy(self.compute, &self.velocities_device)
	graphic.compute_buffer_destroy(self.compute, &self.radii_host)
	graphic.compute_buffer_destroy(self.compute, &self.selected_host)
	graphic.compute_buffer_destroy(self.compute, &self.live_host)
	for &set in self.render_sets {
		graphic.compute_buffer_destroy(self.compute, &set.bodies_device)
		graphic.compute_buffer_destroy(self.compute, &set.radii_device)
		graphic.compute_buffer_destroy(self.compute, &set.selected_device)
		graphic.compute_buffer_destroy(self.compute, &set.live_device)
		sync.atomic_store(&set.state, u32(Render_Set_State.FREE))
		sync.atomic_store(&set.release_value, u64(0))
		sync.atomic_store(&set.published_value, u64(0))
		sync.atomic_store(&set.published_count, u32(0))
	}
	_gpu_tree_release(self)
	self.capacity = 0
	self.render_ready = false
	self.published_set = -1
}

@(private)
_gpu_gravity_reserve :: proc(self: ^Gpu_Gravity, count: int) -> bool {
	if count <= self.capacity {return true}

	capacity := max(count, 1024)
	power := 1
	for power < capacity {power <<= 1}
	capacity = power
	_gpu_gravity_release_buffers(self)

	body_bytes := u64(capacity * size_of(Gpu_Body_Record))
	velocity_bytes := u64(capacity * size_of(Gpu_Velocity_Record))
	scalar_bytes := u64(capacity * size_of(u32))
	self.bodies_host = graphic.compute_buffer_create(self.compute, body_bytes, {.TRANSFER_SRC}, .HOST, .EXCLUSIVE) or_return
	self.bodies_device = graphic.compute_buffer_create(
		self.compute,
		body_bytes,
		{.STORAGE, .TRANSFER_DST},
		.DEVICE,
		.EXCLUSIVE,
	) or_return
	self.radii_device = graphic.compute_buffer_create(
		self.compute,
		scalar_bytes,
		{.STORAGE, .TRANSFER_DST},
		.DEVICE,
		.EXCLUSIVE,
	) or_return
	self.velocities_host = graphic.compute_buffer_create(
		self.compute,
		velocity_bytes,
		{.TRANSFER_SRC, .TRANSFER_DST},
		.HOST,
		.EXCLUSIVE,
	) or_return
	self.velocities_device = graphic.compute_buffer_create(
		self.compute,
		velocity_bytes,
		{.STORAGE, .TRANSFER_DST, .TRANSFER_SRC},
		.DEVICE,
		.EXCLUSIVE,
	) or_return
	self.radii_host = graphic.compute_buffer_create(self.compute, scalar_bytes, {.TRANSFER_SRC}, .HOST, .EXCLUSIVE) or_return
	self.selected_host = graphic.compute_buffer_create(self.compute, scalar_bytes, {.TRANSFER_SRC}, .HOST, .EXCLUSIVE) or_return
	self.live_host = graphic.compute_buffer_create(self.compute, scalar_bytes, {.TRANSFER_SRC}, .HOST, .EXCLUSIVE) or_return
	for &set in self.render_sets {
		set.bodies_device = graphic.compute_buffer_create(
			self.compute,
			body_bytes,
			{.STORAGE, .TRANSFER_DST},
			.DEVICE,
			.RENDER,
		) or_return
		set.radii_device = graphic.compute_buffer_create(
			self.compute,
			scalar_bytes,
			{.STORAGE, .TRANSFER_DST},
			.DEVICE,
			.RENDER,
		) or_return
		set.selected_device = graphic.compute_buffer_create(
			self.compute,
			scalar_bytes,
			{.STORAGE, .TRANSFER_DST},
			.DEVICE,
			.RENDER,
		) or_return
		set.live_device = graphic.compute_buffer_create(
			self.compute,
			scalar_bytes,
			{.STORAGE, .TRANSFER_DST},
			.DEVICE,
			.RENDER,
		) or_return
	}
	if self.mode == .OCTREE && !_gpu_tree_reserve(self, capacity) {return false}
	self.capacity = capacity
	self.render_mode = self.mode == .OCTREE ? 0 : 1
	self.render_ready = true
	log.debugf(
		"[GPU PHYSICS] Buffers grown to %d bodies (%d KiB bodies, %d KiB velocities)",
		capacity,
		body_bytes / 1024,
		velocity_bytes / 1024,
	)
	return true
}

gpu_gravity_request_shader_reload :: proc(self: ^Gpu_Gravity) {
	if self == nil {return}
	sync.atomic_store(&self.shader_reload_requested, u32(1))
}

@(private)
_gpu_gravity_reload_shaders :: proc(self: ^Gpu_Gravity) {
	if sync.atomic_load(&self.shader_reload_requested) == 0 {return}
	sync.atomic_store(&self.shader_reload_requested, u32(0))
	if self.pending {
		graphic.compute_wait(self.compute, self.pending_value)
	}
	if !graphic.compute_reload_pipelines(self.compute) {
		log.errorf("[GPU PHYSICS] Compute shader reload failed; keeping the live pipelines")
	}
}

@(private)
_gpu_gravity_submit :: proc(user: rawptr, w: ^ecs.World, bodies: []u32, seconds: f64) -> bool {
	self := cast(^Gpu_Gravity)user
	_gpu_gravity_reload_shaders(self)
	switch self.mode {
	case .BRUTE_FORCE:
		return _gpu_brute_submit(self, w, bodies, seconds)
	case .OCTREE:
		return _gpu_tree_submit(self, w, bodies, seconds)
	}
	return false
}

@(private)
_gpu_gravity_build_tree :: proc(
	user: rawptr,
	w: ^ecs.World,
	bodies: []u32,
	max_depth: int,
	min_half: f32,
) -> (
	info: physics.Tree_Info,
	ok: bool,
) {
	self := cast(^Gpu_Gravity)user
	return _gpu_tree_build(self, w, bodies, max_depth, min_half)
}

@(private)
_gpu_gravity_finish :: proc(
	user: rawptr,
	w: ^ecs.World,
	bodies: []u32,
	contacts: ^[dynamic]physics.Contact,
) -> bool {
	self := cast(^Gpu_Gravity)user
	if !self.pending {return true}
	self.pending = false
	graphic.compute_wait(self.compute, self.pending_value)
	switch self.mode {
	case .BRUTE_FORCE:
		return _gpu_brute_finish(self, w, bodies)
	case .OCTREE:
		return _gpu_tree_finish(self, w, bodies, contacts)
	}
	return false
}

@(private)
_gpu_brute_submit :: proc(self: ^Gpu_Gravity, w: ^ecs.World, bodies: []u32, seconds: f64) -> bool {
	count := len(bodies)
	if count == 0 {return true}
	if count > self.capacity {
		log.errorf("[GPU PHYSICS] %d bodies exceed the reserved capacity %d", count, self.capacity)
		return false
	}

	view := physics.body_view(w)
	records := cast([^]Gpu_Body_Record)self.bodies_host.mapped
	velocities := cast([^]Gpu_Velocity_Record)self.velocities_host.mapped
	radii := cast([^]f32)self.radii_host.mapped
	selected := cast([^]u32)self.selected_host.mapped
	live := cast([^]u32)self.live_host.mapped
	max_entity: u32
	for k in 0 ..< count {
		entity := bodies[k]
		if entity > max_entity {max_entity = entity}
		position := physics.Vec3(view.position[entity])
		velocity := physics.Vec3(view.velocity[entity])
		records[k] = {position.x, position.y, position.z, f32(view.mass[entity])}
		velocities[k] = {velocity.x, velocity.y, velocity.z, 0}
		radii[entity] = f32(view.radius[entity])
		selected[entity] = bool(view.selected[entity]) ? 1 : 0
		live[k] = entity
	}

	cmd := graphic.compute_begin(self.compute)
	set_index := _render_set_acquire(self)
	solve_bodies := set_index >= 0 ? self.render_sets[set_index].bodies_device : self.bodies_device
	body_bytes := u64(count * size_of(Gpu_Body_Record))
	velocity_bytes := u64(count * size_of(Gpu_Velocity_Record))
	pool_bytes := u64((int(max_entity) + 1) * size_of(u32))
	live_bytes := u64(count * size_of(u32))

	graphic.compute_upload(self.compute, cmd, self.bodies_host, solve_bodies, body_bytes)
	graphic.compute_upload(
		self.compute,
		cmd,
		self.velocities_host,
		self.velocities_device,
		velocity_bytes,
		write = true,
	)
	if set_index >= 0 {
		set := &self.render_sets[set_index]
		graphic.compute_upload(self.compute, cmd, self.radii_host, set.radii_device, pool_bytes)
		graphic.compute_upload(self.compute, cmd, self.selected_host, set.selected_device, pool_bytes)
		graphic.compute_upload(self.compute, cmd, self.live_host, set.live_device, live_bytes)
	}

	push := Gpu_Force_Push{body_count = u32(count), dt = f32(seconds)}
	binds := [2]gfx.Bind {
		{binding = 0, buffer = solve_bodies, size = body_bytes},
		{binding = 1, buffer = self.velocities_device, size = velocity_bytes},
	}
	groups := u32((count + GPU_GRAVITY_BRUTE_WORKGROUP - 1) / GPU_GRAVITY_BRUTE_WORKGROUP)
	graphic.compute_pass(
		self.compute,
		cmd,
		self.pipeline,
		binds[:],
		{groups = {groups, 1, 1}},
		&push,
		size_of(Gpu_Force_Push),
	)
	graphic.compute_readback(self.compute, cmd, self.velocities_device, 0, self.velocities_host, 0, velocity_bytes)

	self.pending_value = graphic.compute_submit(self.compute, cmd)
	self.pending = true
	if set_index >= 0 {
		_render_set_publish(self, set_index, count, self.pending_value)
	}
	return true
}

@(private)
_gpu_brute_finish :: proc(self: ^Gpu_Gravity, w: ^ecs.World, bodies: []u32) -> bool {
	vel := ecs.world_pool(w, physics.Velocity).data
	results := cast([^]Gpu_Velocity_Record)self.velocities_host.mapped
	for k in 0 ..< len(bodies) {
		entity := bodies[k]
		record := results[k]
		vel[entity] = physics.Velocity(physics.Vec3{record[0], record[1], record[2]})
	}
	return true
}
