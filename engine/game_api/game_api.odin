package game_api

import ecs "engine:ecs"
import found "engine:foundation"
import gfx "engine:graphics/shared"

ABI_VERSION :: 1

GAME_STATE_BYTES :: 64 * 1024

Game_State :: struct #align(16) {
	bytes: [GAME_STATE_BYTES]u8,
}

Game_Context :: struct {
	abi_version: u32,
	_pad:        u32,
	world:       ^ecs.World,
	config:      ^found.Config,
	state:       ^Game_State,
	input:       ^gfx.Input_State,
	tick:        u64,
	reseed_render: proc(user: rawptr),
	user:          rawptr,
}

Game_Api :: struct {
	api_version: proc() -> u32,
	init:        proc(ctx: ^Game_Context) -> bool,
	reload:      proc(ctx: ^Game_Context) -> bool,
	tick:        proc(ctx: ^Game_Context, dt: f32),
	shutdown:    proc(ctx: ^Game_Context),
}
