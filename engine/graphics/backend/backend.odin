package vk

import gfx "engine:graphics/shared"
import found "engine:foundation"
import "core:log"
import "core:sync"
import "core:time"
import "vendor:vulkan"

Backend :: struct {
	window:          ^Window,
	gpu:             GPU,
	command_pool:    CommandPool,
	swapchain:       SwapChain,
	config:          Pipeline_Config,
	pipelines:       Pipeline_Registry,
	main_pipeline:   Pipeline_ID,
	frame_graph:     Frame_Graph,
	push:            Push_Descriptors,
	model:           Model,
	direct_pipeline: Pipeline_ID,
	direct_push:     Push_Descriptors,
	direct_valid:    bool,
	stream:          Instance_Stream,
	stream_handle:   Stream_Handle,
	stream_ops:      Stream_Ops,
	direct_release_value: u64,
	direct_logged:   bool,
	direct_count:    int,
	frame_timeline:  Timeline,
	instances:       InstanceBuffer,
	packet:          ^gfx.Frame_Packet,
	frame_color:     Render_Target,
	pick_readback:   [MAX_FRAMES_IN_FLIGHT]Buffer,
	pick_pending:    [MAX_FRAMES_IN_FLIGHT]bool,
	current_frame:   u32,
	shader_reload_requested:      u32,
	frame_graph_reload_requested: u32,
}

backend_init :: proc(window: ^Window) -> (result: ^Backend, ok: bool) {
	self := new(Backend)
	committed := false
	defer if !committed {backend_destroy(self)}

	self.window = window
	log.infof("========================================")
	log.infof("[VULKAN] BACKEND INITIALIZATION START")
	log.infof("========================================")
	self.gpu = gpu_init(window) or_return
	self.command_pool = command_pool_init(&self.gpu) or_return
	self.swapchain = swapchain_init(&self.gpu, window) or_return
	self.config = renderer_pipeline_config()
	self.pipelines = pipeline_registry_init(&self.gpu)
	color_formats := [2]vulkan.Format{self.swapchain.image_format, PICK_COLOR_FORMAT}
	self.main_pipeline = pipeline_registry_add(&self.pipelines, "main", self.config, color_formats[:], self.swapchain.depth_format) or_return
	_backend_create_pick_resources(self) or_return
	self.model = model_init(&self.gpu, &self.command_pool, 30, 30) or_return
	self.push = push_descriptors_init(&self.gpu, RENDERER_PUSH_BINDINGS[:]) or_return
	if !push_descriptors_validate(&self.push, pipeline_registry_get(&self.pipelines, self.main_pipeline)) {return nil, false}
	self.frame_timeline = timeline_init(&self.gpu) or_return
	_backend_init_direct(self) or_return
	self.instances = instance_buffer_init(&self.gpu)
	self.frame_graph = frame_graph_load(&self.gpu, FRAME_GRAPH_PATH, &self.pipelines) or_return
	self.frame_graph.resolve = _backend_resolve_import
	self.frame_graph.resolve_user = self
	self.frame_graph.record = _backend_record_pass
	self.frame_graph.record_user = self
	log.infof("========================================")
	log.infof("[VULKAN] BACKEND INITIALIZATION COMPLETE")
	log.infof("========================================")
	committed = true
	return self, true
}

backend_destroy :: proc(self: ^Backend) {
	if self == nil {return}
	log.infof("[VULKAN] Backend shutdown...")
	gpu_wait(&self.gpu)
	timeline_destroy(&self.frame_timeline)
	model_destroy(&self.model); push_descriptors_destroy(&self.push)
	push_descriptors_destroy(&self.direct_push)
	instance_buffer_destroy(&self.instances)
	_backend_destroy_pick_resources(self)
	frame_graph_destroy(&self.frame_graph)
	pipeline_registry_destroy(&self.pipelines); swapchain_destroy(&self.swapchain); command_pool_destroy(&self.command_pool); gpu_destroy(&self.gpu)
	free(self)
	log.infof("[VULKAN] Backend shutdown complete")
}

backend_instances_seed :: proc(self: ^Backend, bodies: []u32, radii: []f32, selected: []u8) {
	if self == nil {return}
	instance_buffer_write_static(&self.instances, bodies, radii, selected)
}

backend_instances_reseed :: proc(self: ^Backend, bodies: []u32, radii: []f32, selected: []u8) {
	if self == nil {return}
	timeline_wait(&self.frame_timeline, self.frame_timeline.value)
	instance_buffer_write_static(&self.instances, bodies, radii, selected)
}

backend_set_stream_producer :: proc(self: ^Backend, handle: Stream_Handle, ops: Stream_Ops) {
	if self == nil {return}
	if self.direct_valid {backend_clear_stream(self)}
	self.stream_handle = handle
	self.stream_ops = ops
	if ops.set_frame_timeline != nil {
		ops.set_frame_timeline(handle, gfx.Semaphore(u64(self.frame_timeline.semaphore)))
	}
}

backend_pump_stream :: proc(self: ^Backend) -> bool {
	if self == nil || self.stream_ops.claim == nil {return false}
	stream, ok := self.stream_ops.claim(self.stream_handle)
	if !ok {return false}
	if self.direct_valid && self.stream_ops.release != nil {
		self.stream_ops.release(self.stream_handle, self.stream, self.direct_release_value)
	}
	self.stream = stream
	self.direct_valid = true
	self.direct_release_value = 0
	if !self.direct_logged {
		self.direct_logged = true
		log.infof(
			"[RENDER] Direct instances enabled: %d bodies (mode %d, set %d) from the GPU producer",
			stream.count,
			stream.mode,
			stream.set,
		)
	}
	return true
}

backend_clear_stream :: proc(self: ^Backend) {
	if self == nil {return}
	if self.direct_valid && self.stream_ops.release != nil {
		self.stream_ops.release(self.stream_handle, self.stream, self.direct_release_value)
	}
	self.direct_valid = false
	self.stream = {}
	self.direct_release_value = 0
	self.direct_logged = false
}

backend_instance_mode :: proc(self: ^Backend) -> gfx.Instance_Mode {
	if self != nil && self.direct_valid {return .BACKEND}
	return .CPU
}

backend_request_shader_reload :: proc(self: ^Backend) {
	if self == nil {return}
	sync.atomic_store(&self.shader_reload_requested, u32(1))
}

@(private)
_backend_validate_rebuilt_pipeline :: proc(
	user: rawptr,
	name: string,
	pipeline: ^Pipeline,
) -> bool {
	self := cast(^Backend)user
	switch name {
	case "main":
		if !push_descriptors_validate(&self.push, pipeline) {
			_ = push_descriptors_validate(
				&self.push,
				pipeline_registry_get(&self.pipelines, self.main_pipeline),
			)
			return false
		}
	case "instance_pack":
		if !push_descriptors_validate(&self.direct_push, pipeline) {
			_ = push_descriptors_validate(
				&self.direct_push,
				pipeline_registry_get(&self.pipelines, self.direct_pipeline),
			)
			return false
		}
	}
	return true
}

@(private)
_backend_reload_shaders :: proc(self: ^Backend) {
	if sync.atomic_load(&self.shader_reload_requested) == 0 {return}
	sync.atomic_store(&self.shader_reload_requested, u32(0))

	{
		found.profile_scope("graphics.shader_reload")
		timeline_wait(&self.frame_timeline, self.frame_timeline.value)
		rebuilt, failed := pipeline_registry_rebuild_all(
			&self.pipelines,
			_backend_validate_rebuilt_pipeline,
			self,
		)
		if failed > 0 {
			log.errorf(
				"[HOT] Graphics shaders: %d rebuilt, %d kept the previous pipeline",
				rebuilt,
				failed,
			)
		} else {
			log.infof("[HOT] Graphics shaders reloaded (%d pipelines)", rebuilt)
		}
	}
}

backend_request_frame_graph_reload :: proc(self: ^Backend) {
	if self == nil {return}
	sync.atomic_store(&self.frame_graph_reload_requested, u32(1))
}

@(private)
_backend_validate_frame_graph :: proc(fg: ^Frame_Graph) -> bool {
	if fg == nil {return false}
	for &res in fg.resources {
		if len(res.external) == 0 {continue}
		switch res.external {
		case "swapchain", "depth":
			if res.kind != .texture {
				log.errorf("[FG] Import %q must be a texture", res.external)
				return false
			}
		case "pick_readback", "camera":
			if res.kind != .buffer {
				log.errorf("[FG] Import %q must be a buffer", res.external)
				return false
			}
		case:
			log.errorf("[FG] Unknown import %q", res.external)
			return false
		}
	}
	for &pass in fg.passes {
		switch pass.name {
		case "main", "pick_copy":
		case:
			log.errorf("[FG] No recording proc for pass %q", pass.name)
			return false
		}
	}
	return true
}

@(private)
_backend_reload_frame_graph :: proc(self: ^Backend) {
	if sync.atomic_load(&self.frame_graph_reload_requested) == 0 {return}
	sync.atomic_store(&self.frame_graph_reload_requested, u32(0))

	timeline_wait(&self.frame_timeline, self.frame_timeline.value)
	next, loaded := frame_graph_load(&self.gpu, FRAME_GRAPH_PATH, &self.pipelines)
	if !loaded {return}
	if !_backend_validate_frame_graph(&next) {
		frame_graph_destroy(&next)
		log.errorf("[HOT] Frame graph reload rejected; keeping the live graph")
		return
	}
	next.resolve = _backend_resolve_import
	next.resolve_user = self
	next.record = _backend_record_pass
	next.record_user = self

	old := self.frame_graph
	self.frame_graph = next
	frame_graph_destroy(&old)
	log.infof(
		"[HOT] Frame graph reloaded (%d resources, %d passes)",
		len(self.frame_graph.resources),
		len(self.frame_graph.passes),
	)
}

backend_draw :: proc(
	self: ^Backend,
	packet: ^gfx.Frame_Packet,
) -> (
	status: gfx.Frame_Status,
	result: gfx.Frame_Result,
) {
	if self == nil || packet == nil {return .FATAL, result}
	self.packet = packet
	defer {self.packet = nil}

	_backend_reload_shaders(self)
	_backend_reload_frame_graph(self)

	if sync.atomic_load(&self.window.framebuffer_resized) {
		sync.atomic_store(&self.window.framebuffer_resized, false)
		if !_backend_recreate_if_possible(self) {return .FATAL, result}
		return .RETRY, result
	}

	_backend_pick_resolve_ready(self, &result)

	frame := self.current_frame
	{
		found.profile_scope("graphics.wait_frame")
		swapchain_wait_for_frame(&self.swapchain, frame)
	}
	_backend_pick_resolve_slot(self, frame, &result)
	_backend_verify_stream(self, frame)

	recreate := false
	acquire_result: vulkan.Result
	image_idx: u32
	{
		found.profile_scope("graphics.acquire")
		acquire_result, image_idx = swapchain_acquire_next(&self.swapchain, frame)
	}
	if acquire_result == .ERROR_OUT_OF_DATE_KHR {
		if !_backend_recreate_if_possible(self) {return .FATAL, result}
		return .RETRY, result
	} else if acquire_result != .SUCCESS && acquire_result != .SUBOPTIMAL_KHR {
		log.errorf("[VULKAN] Failed to acquire swapchain image!")
		return .FATAL, result
	} else if acquire_result == .SUBOPTIMAL_KHR {
		recreate = true
	}
	found.profile_mark("graphics.acquired", "frame=%d image=%d", {frame, image_idx})

	swapchain_prepare_frame(&self.swapchain, frame, image_idx)
	command_pool_reset(&self.command_pool, frame)
	command_buffer := command_pool_begin(&self.command_pool, frame)
	self.frame_color = swapchain_color_target(&self.swapchain, image_idx)
	fg_set_pass_enabled(&self.frame_graph, "pick_copy", packet.pick.requested)
	if self.direct_valid {
		found.profile_scope_args("graphics.instance_pack", "n=%d", {self.stream.count})
		self.direct_count = _backend_pack_instances(self, command_buffer, frame)
	}
	{
		found.profile_scope_args("graphics.framegraph", "frame=%d", {frame})
		if !frame_graph_execute(&self.frame_graph, command_buffer, frame, self.swapchain.extent) {
			log.errorf("[FG] Frame graph execution failed")
			return .FATAL, result
		}
	}
	command_pool_end(&self.command_pool, command_buffer)

	submit_result: vulkan.Result
	frame_value := timeline_next(&self.frame_timeline)
	{
		found.profile_scope("graphics.submit")
		wait_semaphore: vulkan.Semaphore
		wait_value: u64
		if self.direct_valid {
			wait_semaphore = vulkan.Semaphore(u64(self.stream.semaphore))
			wait_value = self.stream.value
		}
		submit_result = swapchain_submit(
			&self.swapchain,
			command_buffer,
			frame,
			image_idx,
			wait_semaphore,
			wait_value,
			self.frame_timeline.semaphore,
			frame_value,
		)
	}
	if submit_result != .SUCCESS {
		log.errorf("[VULKAN] Failed to submit frame!")
		return .FATAL, result
	}
	if self.direct_valid {
		self.direct_release_value = frame_value
	}

	present_result: vulkan.Result
	{
		found.profile_scope("graphics.present")
		present_result = swapchain_present(&self.swapchain, frame, image_idx)
	}
	if present_result == .ERROR_OUT_OF_DATE_KHR || present_result == .SUBOPTIMAL_KHR {
		recreate = true
	} else if present_result != .SUCCESS {
		log.errorf("[VULKAN] Failed to present!")
		return .FATAL, result
	}
	if sync.atomic_load(&self.window.framebuffer_resized) {recreate = true}

	if recreate {
		found.profile_mark("graphics.recreate", "frame=%d", {frame})
		sync.atomic_store(&self.window.framebuffer_resized, false)
		if !_backend_recreate_if_possible(self) {return .FATAL, result}
	}

	self.current_frame = (self.current_frame + 1) % MAX_FRAMES_IN_FLIGHT
	return .OK, result
}

@(private)
_backend_init_direct :: proc(self: ^Backend) -> bool {
	pipeline, built := pipeline_registry_add_compute(
		&self.pipelines,
		"instance_pack",
		Compute_Config{shaders = []Shader_Spec{{job = DIRECT_SHADER}}},
	)
	if !built {return false}
	self.direct_pipeline = pipeline
	self.direct_push = push_descriptors_init(&self.gpu, DIRECT_PUSH_BINDINGS[:]) or_return
	if !push_descriptors_validate(
		&self.direct_push,
		pipeline_registry_get(&self.pipelines, self.direct_pipeline),
	) {
		return false
	}
	return true
}

@(private)
_backend_create_pick_resources :: proc(self: ^Backend) -> bool {
	for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
		self.pick_readback[i] = buffer_init(&self.gpu, size_of(u32), {.TRANSFER_DST}, .HostVisible) or_return
	}
	return true
}

@(private)
_backend_destroy_pick_resources :: proc(self: ^Backend) {
	for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
		buffer_destroy(&self.pick_readback[i])
		self.pick_pending[i] = false
	}
}

@(private)
_backend_recreate_swapchain :: proc(self: ^Backend) -> bool {
	swapchain_recreate(&self.swapchain) or_return
	main := pipeline_registry_get(&self.pipelines, self.main_pipeline)
	format_changed := main.color_format != self.swapchain.image_format || main.depth_format != self.swapchain.depth_format
	if format_changed {
		pipeline_registry_destroy(&self.pipelines)
		self.pipelines = pipeline_registry_init(&self.gpu)
		color_formats := [2]vulkan.Format{self.swapchain.image_format, PICK_COLOR_FORMAT}
		self.main_pipeline = pipeline_registry_add(&self.pipelines, "main", self.config, color_formats[:], self.swapchain.depth_format) or_return
		push_descriptors_destroy(&self.direct_push)
		_backend_init_direct(self) or_return
	}
	_backend_destroy_pick_resources(self)
	_backend_create_pick_resources(self) or_return
	return true
}

@(private)
_backend_recreate_if_possible :: proc(self: ^Backend) -> bool {
	if !window_framebuffer_valid(self.window) {
		time.sleep(16 * time.Millisecond)
		return true
	}
	return _backend_recreate_swapchain(self)
}

@(private)
_backend_resolve_import :: proc(user: rawptr, name: string, frame: u32, out: ^Fg_Resolved) -> bool {
	self := cast(^Backend)user
	switch name {
	case "swapchain":
		out.target = self.frame_color
	case "depth":
		out.target = swapchain_depth_target(&self.swapchain, frame)^
	case "pick_readback":
		out.is_buffer = true
		out.buffer = self.pick_readback[frame].buffer
	case "camera":
		out.is_buffer = true
		out.buffer = push_descriptors_buffer(&self.push, CAMERA_SET, CAMERA_BINDING, frame)
	case:
		log.errorf("[FG] Unknown import %q", name)
		return false
	}
	return true
}

@(private)
_backend_record_pass :: proc(user: rawptr, fg: ^Frame_Graph, pass: ^Fg_Pass, cmd: vulkan.CommandBuffer, frame: u32) {
	self := cast(^Backend)user
	switch pass.name {
	case "main":
		_backend_draw_main(self, cmd, frame, pass)
	case "pick_copy":
		_backend_copy_pick(self, fg, cmd, frame)
	case:
		log.errorf("[FG] No recording proc for pass %q", pass.name)
	}
}

@(private)
_backend_current_draw :: proc(self: ^Backend) -> ^gfx.Draw {
	if self.packet == nil || len(self.packet.draws) == 0 {return nil}
	return &self.packet.draws[0]
}

@(private)
_backend_draw_main :: proc(self: ^Backend, cmd: vulkan.CommandBuffer, frame: u32, pass: ^Fg_Pass) {
	pipeline := pipeline_registry_get(&self.pipelines, pass.pipeline)

	ubo := self.packet.camera
	push_descriptors_write(&self.push, CAMERA_SET, CAMERA_BINDING, frame, &ubo, size_of(gfx.Camera_Uniforms))

	valid := 0
	if self.direct_valid {
		valid = self.direct_count
	} else if draw := _backend_current_draw(self); draw != nil {
		if draw.material != pass.pipeline_name {
			log.errorf("[FG] Draw material %q does not match pass pipeline %q", draw.material, pass.pipeline_name)
		}
		n := len(draw.positions)
		if n > 0 {
			found.profile_scope_args("graphics.instances", "n=%d", {n})
			instance_buffer_update_positions(&self.instances, frame, draw.positions, draw.selected)
			valid = n
		}
	}
	found.profile_scope("graphics.push_descriptors")
	push_descriptors_flush(&self.push, cmd, pipeline.layout, frame)
	model_bind(&self.model, cmd, MESH_BINDING)
	instance_buffer_bind(&self.instances, cmd, frame, INSTANCE_BINDING)
	if valid > 0 {
		found.profile_scope_args("graphics.draw_indexed", "instances=%d", {valid})
		vulkan.CmdDrawIndexed(cmd, self.model.index_count, u32(valid), 0, 0, 0)
	}
}

@(private)
_buffer_handle :: proc(b: gfx.Buffer) -> vulkan.Buffer {
	if b.id == nil {return 0}
	return (cast(^Buffer)b.id).buffer
}

@(private)
_backend_verify_stream :: proc(self: ^Backend, frame: u32) {
	when ODIN_DEBUG {
		if !self.direct_valid || self.stream.verify == nil {return}
		count := min(self.stream.count, self.instances.capacity)
		instances := cast([^]InstanceData)self.instances.buffers[frame].mapped
		if count == 0 || instances == nil {return}
		self.stream.verify(self.stream.verify_user, frame, instances, count)
	}
}

@(private)
_backend_pack_instances :: proc(self: ^Backend, cmd: vulkan.CommandBuffer, frame: u32) -> int {
	view := &self.stream
	count := min(view.count, self.instances.capacity)
	if count <= 0 {return 0}

	pipeline := pipeline_registry_get(&self.pipelines, self.direct_pipeline)
	pipeline_bind_compute(pipeline, cmd)
	push := Instance_Pack_Push{count = u32(count), mode = view.mode}
	pipeline_push_constants(pipeline, cmd, &push, size_of(Instance_Pack_Push))

	pool_range := vulkan.DeviceSize(view.capacity * size_of(u32))
	bodies_range := vulkan.DeviceSize(view.capacity * view.body_stride)
	live_range := vulkan.DeviceSize(count * size_of(u32))
	push_descriptors_bind_buffer(&self.direct_push, DIRECT_SET, DIRECT_BODIES_BINDING, frame, _buffer_handle(view.bodies), 0, bodies_range)
	push_descriptors_bind_buffer(&self.direct_push, DIRECT_SET, DIRECT_RADII_BINDING, frame, _buffer_handle(view.radii), 0, pool_range)
	push_descriptors_bind_buffer(&self.direct_push, DIRECT_SET, DIRECT_SELECTED_BINDING, frame, _buffer_handle(view.selected), 0, pool_range)
	push_descriptors_bind_buffer(&self.direct_push, DIRECT_SET, DIRECT_LIVE_BINDING, frame, _buffer_handle(view.live), 0, live_range)
	instances := &self.instances.buffers[frame]
	push_descriptors_bind_buffer(&self.direct_push, DIRECT_SET, DIRECT_INSTANCES_BINDING, frame, instances.buffer, 0, instances.size)
	push_descriptors_flush(&self.direct_push, cmd, pipeline.layout, frame)

	groups := u32((count + DIRECT_WORKGROUP - 1) / DIRECT_WORKGROUP)
	vulkan.CmdDispatch(cmd, groups, 1, 1)

	buffer_barrier(
		cmd,
		instances.buffer,
		0,
		instances.size,
		{.COMPUTE_SHADER},
		{.VERTEX_INPUT},
		{.SHADER_STORAGE_WRITE},
		{.VERTEX_ATTRIBUTE_READ},
	)
	return count
}

@(private)
_backend_copy_pick :: proc(self: ^Backend, fg: ^Frame_Graph, cmd: vulkan.CommandBuffer, frame: u32) {
	if self.packet == nil || self.pick_pending[frame] {return}
	pick := self.packet.pick
	if !pick.requested {return}

	target := fg_texture(fg, "pick_id")
	if target == nil || target.image == 0 {return}
	x := u32(clamp(pick.u, 0, 1) * f32(target.extent.width - 1) + 0.5)
	y := u32(clamp(pick.v, 0, 1) * f32(target.extent.height - 1) + 0.5)

	region := vulkan.BufferImageCopy{
		bufferOffset     = 0,
		bufferRowLength   = 0,
		bufferImageHeight = 0,
		imageSubresource = vulkan.ImageSubresourceLayers {
			aspectMask = {.COLOR},
			mipLevel = 0,
			baseArrayLayer = 0,
			layerCount = 1,
		},
		imageOffset = vulkan.Offset3D{x = i32(x), y = i32(y), z = 0},
		imageExtent = vulkan.Extent3D{width = 1, height = 1, depth = 1},
	}
	vulkan.CmdCopyImageToBuffer(cmd, target.image, .TRANSFER_SRC_OPTIMAL, fg_buffer(fg, "pick_readback"), 1, &region)
	self.pick_pending[frame] = true
	log.debugf("[PICK] copy (%d, %d) slot=%d", x, y, frame)
}

@(private)
_backend_pick_resolve_slot :: proc(self: ^Backend, frame: u32, result: ^gfx.Frame_Result) {
	if !self.pick_pending[frame] {return}
	id := (cast(^u32)self.pick_readback[frame].mapped)^
	result.picked = i32(-1)
	if id != 0 {result.picked = i32(id - 1)}
	result.has_pick = true
	self.pick_pending[frame] = false
	log.debugf("[PICK] slot %d instance %d", frame, result.picked)
}

@(private)
_backend_pick_resolve_ready :: proc(self: ^Backend, result: ^gfx.Frame_Result) {
	for frame in 0 ..< MAX_FRAMES_IN_FLIGHT {
		if !self.pick_pending[frame] {continue}
		if vulkan.GetFenceStatus(self.gpu.device, self.swapchain.in_flight_fences[frame]) == .SUCCESS {
			_backend_pick_resolve_slot(self, u32(frame), result)
		}
	}
}
