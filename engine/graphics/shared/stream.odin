package gfx

InstanceData :: struct #packed {
	position: Vec3,
	radius:   f32,
	selected: i32,
	_pad:     [12]u8,
}

#assert(size_of(InstanceData) == 32)

Stream_Handle :: distinct rawptr

Stream_Ops :: struct {
	claim:   proc(handle: Stream_Handle) -> (stream: Instance_Stream, ok: bool),
	release: proc(handle: Stream_Handle, stream: Instance_Stream, frame_value: u64),
	set_frame_timeline: proc(handle: Stream_Handle, semaphore: Semaphore),
}

Instance_Stream :: struct {
	bodies:     Buffer,
	radii:      Buffer,
	selected:   Buffer,
	live:       Buffer,
	mode:       u32,
	count:      int,
	capacity:   int,
	body_stride: int,
	semaphore:  Semaphore,
	value:      u64,
	set:        u32,
	verify:      proc(user: rawptr, frame: u32, instances: [^]InstanceData, count: int),
	verify_user: rawptr,
}
