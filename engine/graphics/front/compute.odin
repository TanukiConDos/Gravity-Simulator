package graphic

import gfx "engine:graphics/shared"
import vk "engine:graphics/backend"

renderer_compute :: proc(self: ^Renderer) -> gfx.Compute {
	if self == nil || self.backend == nil {return nil}
	if self.compute == nil {
		attached, ok := vk.compute_attach(self.backend)
		if !ok {return nil}
		self.compute = attached
	}
	return vk.compute_handle(self.compute)
}

compute_info :: proc(c: gfx.Compute) -> gfx.Info {
	return vk.compute_device_info(c)
}

compute_timeline :: proc(c: gfx.Compute) -> gfx.Semaphore {
	return vk.compute_timeline_handle(c)
}

compute_semaphore_value :: proc(c: gfx.Compute, semaphore: gfx.Semaphore) -> u64 {
	return vk.compute_semaphore_value(c, semaphore)
}

compute_buffer_create :: proc(
	c: gfx.Compute,
	bytes: u64,
	usage: gfx.Usage,
	memory: gfx.Memory,
	sharing: gfx.Sharing,
) -> (
	result: gfx.Buffer,
	ok: bool,
) {
	return vk.compute_buffer_create(c, bytes, usage, memory, sharing)
}

compute_buffer_destroy :: proc(c: gfx.Compute, buffer: ^gfx.Buffer) {
	vk.compute_buffer_destroy(c, buffer)
}

compute_pipeline_create :: proc(
	c: gfx.Compute,
	name, job: string,
	bindings: []u32,
) -> (
	result: gfx.Pipeline,
	ok: bool,
) {
	return vk.compute_pipeline_create(c, name, job, bindings)
}

compute_reload_pipelines :: proc(c: gfx.Compute) -> bool {
	return vk.compute_reload_pipelines(c)
}

compute_begin :: proc(c: gfx.Compute) -> gfx.Command {
	return vk.compute_start(c)
}

compute_upload :: proc(
	c: gfx.Compute,
	cmd: gfx.Command,
	host: gfx.Buffer,
	device: gfx.Buffer,
	bytes: u64,
	write := false,
) {
	vk.compute_barrier(c, cmd, host, 0, bytes, .HOST_WRITE, .TRANSFER_READ)
	vk.compute_copy(c, cmd, host, 0, device, 0, bytes)
	vk.compute_barrier(c, cmd, device, 0, bytes, .TRANSFER_WRITE, write ? .SHADER_RW : .SHADER_READ)
}

compute_readback :: proc(
	c: gfx.Compute,
	cmd: gfx.Command,
	src: gfx.Buffer,
	src_offset: u64,
	dst: gfx.Buffer,
	dst_offset: u64,
	bytes: u64,
) {
	vk.compute_barrier(c, cmd, src, src_offset, bytes, .SHADER_WRITE, .TRANSFER_READ)
	vk.compute_copy(c, cmd, src, src_offset, dst, dst_offset, bytes)
	vk.compute_barrier(c, cmd, dst, dst_offset, bytes, .TRANSFER_WRITE, .HOST_READ)
}

compute_zero :: proc(c: gfx.Compute, cmd: gfx.Command, buffer: gfx.Buffer, offset, bytes: u64) {
	vk.compute_fill_zero(cmd, buffer, offset, bytes)
	vk.compute_barrier(c, cmd, buffer, offset, bytes, .TRANSFER_WRITE, .SHADER_RW)
}

compute_advance :: proc(
	c: gfx.Compute,
	cmd: gfx.Command,
	buffer: gfx.Buffer,
	offset, bytes: u64,
	indirect := false,
) {
	vk.compute_advance(c, cmd, buffer, offset, bytes, indirect)
}

compute_pass :: proc(
	c: gfx.Compute,
	cmd: gfx.Command,
	pipeline: gfx.Pipeline,
	binds: []gfx.Bind,
	dispatch: gfx.Dispatch,
	push: rawptr = nil,
	push_bytes: u32 = 0,
) {
	vk.compute_bind_pipeline(c, cmd, pipeline)
	if push_bytes > 0 {
		vk.compute_push_constants(c, cmd, pipeline, push, push_bytes)
	}
	vk.compute_bind_buffers(c, cmd, pipeline, binds)
	if dispatch.indirect.id != nil {
		vk.compute_dispatch_indirect(cmd, dispatch.indirect, dispatch.offset)
	} else {
		vk.compute_dispatch(cmd, dispatch.groups)
	}
}

compute_submit :: proc(c: gfx.Compute, cmd: gfx.Command) -> u64 {
	return vk.compute_finish(c, cmd)
}

compute_wait :: proc(c: gfx.Compute, value: u64) {
	vk.compute_await(c, value)
}
