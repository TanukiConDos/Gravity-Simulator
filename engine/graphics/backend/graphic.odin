package vk

import gfx "engine:graphics/shared"

@(private)
MAX_FRAMES_IN_FLIGHT :: 2

@(private)
COMPUTE_SLOTS :: 3

@(private)
PUSH_DESCRIPTOR_SLOTS :: max(MAX_FRAMES_IN_FLIGHT, COMPUTE_SLOTS)

@(private)
MAX_COLOR_ATTACHMENTS :: 4

@(private)
Vec3 :: gfx.Vec3

@(private)
Vertex :: struct #packed {
	pos:   [3]f32,
	color: [3]f32,
}

InstanceData :: gfx.InstanceData
Instance_Stream :: gfx.Instance_Stream
Stream_Handle :: gfx.Stream_Handle
Stream_Ops :: gfx.Stream_Ops
