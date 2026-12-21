package main

import "app"
import ecs "engine:ecs"
import foundation "engine:foundation"
import physics "engine:physics"
import "core:encoding/json"
import "core:log"
import "core:math/rand"
import "core:os"
import "core:strings"

@(private)
_Scene_Body :: struct {
	position: [3]f32 `json:"position"`,
	velocity: [3]f32 `json:"velocity"`,
	mass:     f64    `json:"mass"`,
	radius:   f32    `json:"radius"`,
}

@(private)
_read_json_scene :: proc(filename: string) -> (bodies: []_Scene_Body, success: bool) {
	data, read_err := os.read_entire_file(filename, context.temp_allocator)
	if read_err != nil {
		log.errorf("[SCENE] Cannot read %s", filename)
		return nil, false
	}
	if err := json.unmarshal(data, &bodies); err != nil {
		log.errorf("[SCENE] Cannot parse %s: %v", filename, err)
		delete(bodies)
		return nil, false
	}
	return bodies, true
}

@(private)
_setup :: proc(world: ^ecs.World, config: ^foundation.Config) -> bool {
	switch config.system_creation_mode {
	case .RANDOM:
		sim_random_init(world, config)
	case .FILE:
		sim_file_init(world, config)
	}
	return true
}

@(private)
sim_file_init :: proc(world: ^ecs.World, config: ^foundation.Config) {
	path := strings.concatenate({"./scenes/", config.filename}, context.temp_allocator)
	bodies, success := _read_json_scene(path)
	if !success {
		return
	}
	defer delete(bodies)
	ecs.world_reserve(world, len(bodies) + 1)
	for body in bodies {
		physics.body_spawn(
			world,
			body.position,
			body.velocity,
			body.mass,
			body.radius,
		)
	}
}

@(private)
sim_random_init :: proc(world: ^ecs.World, config: ^foundation.Config) {
	ecs.world_reserve(world, config.num_objects + 2)
	physics.body_spawn(world, {0, 0, 0}, {0, 0, 0}, 6e27, 12371e3)
	physics.body_spawn(world, {0, 383400e3, 0}, {20e3, 0, 0}, 7.35e25, 6737e3)
	for i in 0 ..< config.num_objects {
		x := rand.float32_range(
			-1e10,
			1e10,
		); y := rand.float32_range(-1e10, 1e10); z := rand.float32_range(-1e10, 1e10)
		physics.body_spawn(world, {x, y, z}, {0, 0, 0}, 6e27, 12371e3)
	}
}

main :: proc() {
	if !app.run(
		app.Desc {
			title = "Gravity Simulator - Odin Edition",
			config_path = "./config.json",
			setup = _setup,
		},
	) {
		log.errorf("Simulation exited with an error")
	}
}
