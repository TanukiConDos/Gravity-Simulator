package main

import ecs "engine:ecs"
import foundation "engine:foundation"
import vk "engine:graphics/backend"
import physics_gpu "engine:physics/gpu"
import physics "engine:physics"
import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:time"

_gpu_force_world :: proc(n: int, solver: physics.Gravity_Solver) -> ^ecs.World {
	w := ecs.world_create()
	ecs.world_reserve(w, n)
	spawn_bodies(w, n)
	physics.physics_init(w, foundation.Config{algorithm = .BRUTE_FORCE, worker_threads = 1})
	if solver.submit != nil {physics.physics_set_gravity_solver(w, solver)}
	ecs.world_freeze(w)
	return w
}

_gpu_force_step :: proc(w: ^ecs.World, dt: f32) {
	physics.physics_system_begin(w, dt)
	physics.physics_system_gravity(w, dt)
	physics.physics_finish_gravity(w)
}

_gpu_force_measure :: proc(w: ^ecs.World, ticks: int) -> f64 {
	dt := f32(SIM_DT)
	_gpu_force_step(w, dt)

	start := time.tick_now()
	for _ in 0 ..< ticks {_gpu_force_step(w, dt)}
	return time.duration_milliseconds(time.tick_diff(start, time.tick_now())) / f64(ticks)
}

_gpu_force_compare :: proc(approx_world, exact_world: ^ecs.World) -> CompareResult {
	approx_view := physics.body_view(approx_world)
	exact_view := physics.body_view(exact_world)
	count := min(len(approx_view.bodies), len(exact_view.bodies))

	approx := make([]physics.Vec3, count)
	defer delete(approx)
	exact := make([]physics.Vec3, count)
	defer delete(exact)
	for i in 0 ..< count {
		entity := approx_view.bodies[i]
		approx[i] = physics.Vec3(approx_view.velocity[entity])
		exact[i] = physics.Vec3(exact_view.velocity[entity])
	}
	return compare_accel(approx, exact)
}

_gpu_zero_velocities :: proc(w: ^ecs.World) {
	view := physics.body_view(w)
	for entity in view.bodies {view.velocity[entity] = 0}
}

_gpu_warm_clocks :: proc(solver: ^physics_gpu.Gpu_Gravity, mode: foundation.Algorithm, n: int) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	ecs.world_reserve(w, n)
	spawn_bodies(w, n)
	physics.physics_init(
		w,
		foundation.Config {
			algorithm = mode,
			worker_threads = 1,
			tree_rebuild_interval = 1000,
			max_depth = 16,
			min_half_size = MIN_HALF_SIZE,
		},
	)
	physics.physics_set_gravity_solver(w, physics_gpu.gpu_gravity_backend(solver))
	ecs.world_freeze(w)

	dt := f32(SIM_DT)
	start := time.tick_now()
	for time.tick_since(start) < 400 * time.Millisecond {
		physics.physics_system_begin(w, dt)
		physics.physics_system_gravity(w, dt)
		physics.physics_finish_gravity(w)
	}
}

gpu_force_run :: proc(args: []string) {
	context.logger = log.create_console_logger(.Info)

	n := 4096
	ticks := 3
	samples := 3
	if len(args) > 0 {n = _arg_int(args[0], n)}
	if len(args) > 1 {ticks = _arg_int(args[1], ticks)}
	if len(args) > 2 {samples = _arg_int(args[2], samples)}
	if n <= 0 || ticks <= 0 || samples <= 0 {
		fmt.eprintfln("gpu-force: n, ticks and samples must be positive")
		return
	}

	compute, compute_ok := vk.compute_init_headless()
	if !compute_ok {
		fmt.eprintfln("gpu-force: cannot create a headless compute context")
		os.exit(1)
	}
	defer vk.compute_destroy(compute)
	solver, created := physics_gpu.gpu_gravity_init(vk.compute_handle(compute), nil, .BRUTE_FORCE, n)
	if !created {
		fmt.eprintfln("gpu-force: cannot create the GPU solver")
		os.exit(1)
	}
	defer physics_gpu.gpu_gravity_destroy(solver)
	info := physics_gpu.gpu_gravity_info(solver)

	ensure_workers(1)
	cpu_world := _gpu_force_world(n, {})
	defer ecs.world_destroy(cpu_world)
	gpu_world := _gpu_force_world(n, physics_gpu.gpu_gravity_backend(solver))
	defer ecs.world_destroy(gpu_world)

	_gpu_zero_velocities(cpu_world)
	_gpu_zero_velocities(gpu_world)
	_gpu_force_step(cpu_world, f32(SIM_DT))
	_gpu_force_step(gpu_world, f32(SIM_DT))
	accuracy := _gpu_force_compare(gpu_world, cpu_world)

	cpu_times := make([dynamic]f64, 0, samples)
	defer delete(cpu_times)
	gpu_times := make([dynamic]f64, 0, samples)
	defer delete(gpu_times)
	for _ in 0 ..< samples {
		_gpu_warm_clocks(solver, .BRUTE_FORCE, n)
		append(&gpu_times, _gpu_force_measure(gpu_world, ticks))
	}
	for _ in 0 ..< samples {append(&cpu_times, _gpu_force_measure(cpu_world, ticks))}
	slice.sort(cpu_times[:])
	slice.sort(gpu_times[:])
	cpu_ms := cpu_times[len(cpu_times) / 2]
	gpu_ms := gpu_times[len(gpu_times) / 2]

	fmt.printfln("=== gpu force: n=%d ticks=%d samples=%d ===", n, ticks, samples)
	fmt.printfln(
		"  device=%s compute_queue=%s",
		info.device_name,
		info.dedicated_queue ? "dedicated" : "shared family",
	)
	fmt.printfln("  cpu: %.3f ms/solve (serial brute force + velocity update)", cpu_ms)
	fmt.printfln("  gpu: %.3f ms/solve (pack, upload, dispatch, readback)", gpu_ms)
	fmt.printfln("  speedup: %.1fx", cpu_ms / gpu_ms)
	fmt.printfln(
		"  accuracy vs cpu: mean=%.3e max=%.3e max_abs=%.3e",
		accuracy.mean,
		accuracy.max,
		accuracy.max_abs,
	)
	if accuracy.max > 1e-2 {
		fmt.eprintfln("gpu-force: velocity mismatch too large")
		os.exit(1)
	}
}
