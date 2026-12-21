package gfx

Compute :: distinct rawptr

Command :: struct {
	id:   rawptr,
	slot: u32,
}

Pipeline :: distinct u64

Semaphore :: distinct u64

Buffer :: struct {
	id:     rawptr,
	size:   u64,
	mapped: rawptr,
}

Memory :: enum {
	DEVICE,
	HOST,
}

Sharing :: enum {
	EXCLUSIVE,
	RENDER,
}

Usage_Flag :: enum u8 {
	STORAGE,
	TRANSFER_SRC,
	TRANSFER_DST,
	INDIRECT,
}

Usage :: bit_set[Usage_Flag; u8]

Stage :: enum u8 {
	HOST_WRITE,
	TRANSFER_READ,
	TRANSFER_WRITE,
	SHADER_READ,
	SHADER_RW,
	SHADER_WRITE,
	HOST_READ,
}

Bind :: struct {
	binding: u32,
	buffer:  Buffer,
	offset:  u64,
	size:    u64,
}

Dispatch :: struct {
	groups:   [3]u32,
	indirect: Buffer,
	offset:   u64,
}

Info :: struct {
	device_name:     string,
	dedicated_queue: bool,
	timestamp_valid: bool,
}
