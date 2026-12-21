package graphic

import gfx "engine:graphics/shared"
import vk "engine:graphics/backend"
import ecs "engine:ecs"
import found "engine:foundation"
import "core:log"

Frame_Source_Handle :: distinct rawptr

Frame_Source_Ops :: struct {
	instances: proc(handle: Frame_Source_Handle) -> (positions: []gfx.Vec3, selected: []u8, gpu_active: bool),
	pick:      proc(handle: Frame_Source_Handle, picked: i32),
}

Renderer :: struct {
	window:     ^Window,
	backend:    ^vk.Backend,
	world:      ^ecs.World,
	camera:     ^Camera,
	compute:    ^vk.Compute,
	frame_handle: Frame_Source_Handle,
	frame_ops:    Frame_Source_Ops,
}

renderer_init :: proc(
	window: ^Window,
	world: ^ecs.World,
) -> (
	result: ^Renderer,
	ok: bool,
) {
	if window == nil || window.internal == nil || world == nil {return nil, false}
	backend, backend_ok := vk.backend_init(window.internal)
	if !backend_ok {return nil, false}

	self := new(Renderer)
	committed := false
	defer if !committed {renderer_destroy(self)}

	self.window = window
	self.backend = backend
	self.world = world
	self.camera = ecs.world_resource(world, Camera)

	aspect := f32(16) / f32(9)
	if width, height := vk.window_framebuffer_size(window.internal); width > 0 && height > 0 {
		aspect = f32(width) / f32(height)
	}
	self.camera^ = camera_create(aspect)
	ecs.world_resource(world, Window_Ref).input = &window.internal.input
	_ = ecs.world_resource(world, Pick_Request)

	log.infof("========================================")
	log.infof("[RENDER] FRONT INITIALIZATION COMPLETE")
	log.infof("========================================")
	ecs.world_resource(world, Renderer_Ref).renderer = self
	committed = true
	return self, true
}

graphic_register_systems :: proc(s: ^ecs.Scheduler) {
	input := ecs.scheduler_add(s, "graphic.input", .RENDER, input_system)
	ecs.scheduler_add(s, "graphic.render", .RENDER, renderer_system, after = {input})
}

@(private)
renderer_system :: proc(w: ^ecs.World, delta_seconds: f32) -> bool {
	ref := ecs.world_resource(w, Renderer_Ref)
	if ref.renderer == nil {return true}
	return renderer_draw_frame(ref.renderer)
}

renderer_set_frame_source :: proc(self: ^Renderer, handle: Frame_Source_Handle, ops: Frame_Source_Ops) {
	if self == nil {return}
	self.frame_handle = handle
	self.frame_ops = ops
}

renderer_request_shader_reload :: proc(self: ^Renderer) {
	if self == nil {return}
	vk.backend_request_shader_reload(self.backend)
}

renderer_request_frame_graph_reload :: proc(self: ^Renderer) {
	if self == nil {return}
	vk.backend_request_frame_graph_reload(self.backend)
}

renderer_seed_instances :: proc(self: ^Renderer, bodies: []u32, radii: []f32, selected: []u8) {
	if self == nil {return}
	vk.backend_instances_seed(self.backend, bodies, radii, selected)
}

renderer_reseed_instances :: proc(self: ^Renderer, bodies: []u32, radii: []f32, selected: []u8) {
	if self == nil {return}
	vk.backend_instances_reseed(self.backend, bodies, radii, selected)
}

renderer_set_stream_producer :: proc(self: ^Renderer, handle: gfx.Stream_Handle, ops: gfx.Stream_Ops) {
	if self == nil {return}
	vk.backend_set_stream_producer(self.backend, handle, ops)
}

renderer_destroy :: proc(self: ^Renderer) {
	if self == nil {return}
	if self.compute != nil {
		vk.compute_detach(self.compute)
		self.compute = nil
	}
	if self.world != nil {
		if ref := ecs.world_resource(self.world, Renderer_Ref); ref != nil {ref.renderer = nil}
		if window := ecs.world_resource(self.world, Window_Ref); window != nil {window.input = nil}
	}
	if self.backend != nil {
		vk.backend_destroy(self.backend)
		self.backend = nil
	}
	free(self)
	log.infof("[RENDER] Front renderer shutdown complete")
}

renderer_draw_frame :: proc(self: ^Renderer) -> bool {
	if self.backend == nil || self.world == nil {return false}

	req := ecs.world_resource(self.world, Pick_Request)
	draw := gfx.Draw{mesh = gfx.MESH_PRIMARY, material = "main"}

	if self.frame_handle != nil && self.frame_ops.instances != nil {
		positions: []gfx.Vec3
		selected: []u8
		gpu_active: bool
		{
			found.profile_scope("graphics.frame_source")
			positions, selected, gpu_active = self.frame_ops.instances(self.frame_handle)
		}
		if gpu_active {
			vk.backend_pump_stream(self.backend)
		} else {
			vk.backend_clear_stream(self.backend)
		}
		if vk.backend_instance_mode(self.backend) == .CPU && len(positions) > 0 {
			draw.positions = positions
			draw.selected = selected
		}
	}

	packet := gfx.Frame_Packet {
		camera = camera_uniforms(self.camera),
		draws  = []gfx.Draw{draw},
		pick   = gfx.Pick_Request{requested = req.requested, u = req.u, v = req.v},
	}
	status, result := vk.backend_draw(self.backend, &packet)

	if result.has_pick && self.frame_ops.pick != nil {
		self.frame_ops.pick(self.frame_handle, result.picked)
	}
	switch status {
	case .RETRY:
	case .FATAL:
		return false
	case .OK:
		req.requested = false
	}
	return true
}
