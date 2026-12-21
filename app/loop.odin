package app

import ecs "engine:ecs"
import foundation "engine:foundation"
import hot "engine:hot"
import physics "engine:physics"

@(private)
Context :: struct {
	world:     ^ecs.World,
	scheduler: ^ecs.Scheduler,
	game:      ^hot.Game,
}

@(private)
physics_step :: proc(user: rawptr, dt: f32) -> bool {
	ctx := cast(^Context)user
	hot.game_physics_tick(ctx.game, dt)
	if !ecs.scheduler_run(ctx.scheduler, .PHYSICS, ctx.world, dt) {return false}
	ecs.world_flush(ctx.world)
	hot.game_after_flush(ctx.game)
	return true
}

@(private)
graphics_frame :: proc(user: rawptr, dt: f32) -> bool {
	ctx := cast(^Context)user
	return ecs.scheduler_run(ctx.scheduler, .RENDER, ctx.world, dt)
}

@(private)
config_applied :: proc(user: rawptr) {
	ctx := cast(^Context)user
	physics.physics_reload_config(ctx.world, foundation.config_get()^)
}
