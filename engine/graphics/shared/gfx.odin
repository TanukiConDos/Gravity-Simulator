package gfx

Vec3 :: [3]f32

Camera_Uniforms :: struct #align(16) {
	view: matrix[4, 4]f32,
	proj: matrix[4, 4]f32,
}

#assert(size_of(Camera_Uniforms) == 128)

Mesh_Handle :: distinct u32

MESH_PRIMARY :: Mesh_Handle(1)

Instance_Mode :: enum {
	CPU,
	BACKEND,
}

Input_State :: struct {
	keys:       u32,
	mouse_down: bool,
	cursor_u:   f32,
	cursor_v:   f32,
	fb_width:   i32,
	fb_height:  i32,
	fb_valid:   bool,
}

INPUT_KEY_W     :: u32(1 << 0)
INPUT_KEY_S     :: u32(1 << 1)
INPUT_KEY_A     :: u32(1 << 2)
INPUT_KEY_D     :: u32(1 << 3)
INPUT_KEY_Q     :: u32(1 << 4)
INPUT_KEY_E     :: u32(1 << 5)
INPUT_KEY_UP    :: u32(1 << 6)
INPUT_KEY_DOWN  :: u32(1 << 7)
INPUT_KEY_LEFT  :: u32(1 << 8)
INPUT_KEY_RIGHT :: u32(1 << 9)

Pick_Request :: struct {
	requested: bool,
	u:         f32,
	v:         f32,
}

Draw :: struct {
	mesh:      Mesh_Handle,
	material:  string,
	positions: []Vec3,
	selected:  []u8,
}

Frame_Packet :: struct {
	camera: Camera_Uniforms,
	draws:  []Draw,
	pick:   Pick_Request,
}

Frame_Status :: enum {
	OK,
	RETRY,
	FATAL,
}

Frame_Result :: struct {
	picked:   i32,
	has_pick: bool,
}
