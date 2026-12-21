package graphic

import gfx "engine:graphics/shared"

Vec3 :: gfx.Vec3

Window_Ref :: struct {
	input: ^gfx.Input_State,
}

Renderer_Ref :: struct {
	renderer: ^Renderer,
}

Pick_Request :: struct {
	requested: bool,
	prev_down: bool,
	u:         f32,
	v:         f32,
}
