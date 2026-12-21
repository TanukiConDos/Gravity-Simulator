package app

import ecs "engine:ecs"
import foundation "engine:foundation"
import graphic "engine:graphics/front"
import hot "engine:hot"
import physics "engine:physics"
import physics_gpu "engine:physics/gpu"
import "core:log"
import "core:time"

MAIN_LOOP_TIMEOUT_SEC :: 1.0 / 60.0

PROFILE_TRACE_PATH :: "trace_app.spall"

Desc :: struct {
	title:       string,
	config_path: string,
	setup:       proc(world: ^ecs.World, config: ^foundation.Config) -> bool,
}

run :: proc(desc: Desc) -> bool {
	lowest := log.Level.Info
	when ODIN_DEBUG {
		lowest = log.Level.Debug
	}
	logger := log.create_console_logger(lowest)
	context.logger = logger
	if len(desc.title) > 0 {
		log.infof("%s", desc.title)
	}

	config_path := len(desc.config_path) > 0 ? desc.config_path : "./config.json"
	config := foundation.config_load(config_path)
	defer foundation.config_destroy()

	when foundation.PROFILE_ENABLED {
		foundation.profile_start(PROFILE_TRACE_PATH)
		if len(desc.title) > 0 {foundation.profile_process_name(desc.title)}
		foundation.profile_thread_name("main")
		defer foundation.profile_stop()
		log.infof("profiling to %s (open it in the spall viewer)", PROFILE_TRACE_PATH)
	}

	foundation.job_system_init(&foundation.default_job_system, config.worker_threads)
	defer foundation.job_system_destroy(&foundation.default_job_system)

	world := ecs.world_create()
	defer ecs.world_destroy(world)

	if desc.setup != nil && !desc.setup(world, config) {
		log.errorf("Application setup failed")
		return false
	}
	_ = ecs.world_pool(world, physics.Body)
	if config.hot_game {
		capacity := max(world.capacity, physics.body_count(world))
		ecs.world_reserve(world, capacity + hot.GAME_SPAWN_HEADROOM)
	}

	physics.physics_init(world, config^)
	scheduler := ecs.scheduler_create(&foundation.default_job_system)
	defer ecs.scheduler_destroy(scheduler)
	physics.physics_register_systems(scheduler)

	window, window_ok := graphic.window_init(
		graphic.Window_Spec{title = desc.title, width = 1280, height = 720},
	)
	if !window_ok {
		log.errorf("Failed to create window!")
		return false
	}
	defer graphic.window_destroy(window)

	renderer, renderer_ok := graphic.renderer_init(window, world)
	if !renderer_ok {
		log.errorf("Failed to create renderer!")
		return false
	}
	defer graphic.renderer_destroy(renderer)

	frame_source: Frame_Source
	frame_source_init(&frame_source, renderer, world)
	defer frame_source_destroy(&frame_source)

	graphic.graphic_register_systems(scheduler)
	if !ecs.scheduler_finalize(scheduler) {
		log.errorf("Failed to resolve the system schedule!")
		return false
	}

	gpu_solver: ^physics_gpu.Gpu_Gravity
	if config.gravity_backend == .GPU {
		capacity := max(world.capacity, physics.body_count(world))
		compute := graphic.renderer_compute(renderer)
		if solver, solver_ok := physics_gpu.gpu_gravity_init(compute, world, config.algorithm, capacity); solver_ok {
			gpu_solver = solver
			graphic.renderer_set_stream_producer(
				renderer,
				physics_gpu.stream_handle(solver),
				physics_gpu.stream_ops(),
			)
			physics.physics_set_gravity_solver(world, physics_gpu.gpu_gravity_backend(solver))
			log.infof(
				"GPU gravity enabled (%v): %s",
				config.algorithm,
				physics_gpu.gpu_gravity_info(solver).device_name,
			)
		} else {
			log.warnf("GPU gravity unavailable; falling back to the CPU solver")
		}
	}
	defer if gpu_solver != nil {
		graphic.renderer_set_stream_producer(renderer, nil, {})
		physics_gpu.gpu_gravity_destroy(gpu_solver)
	}

	reload := hot.reload_init(config.hot_reload, renderer, gpu_solver)
	defer hot.reload_destroy(&reload)

	game := hot.game_init(
		config.hot_game,
		hot.Host {
			world = world,
			input = graphic.window_input(window),
			reseed = frame_source_reseed_callback,
			reseed_user = rawptr(&frame_source),
			logger = logger,
		},
	)
	defer hot.game_destroy(game)

	ctx := Context {
		world     = world,
		scheduler = scheduler,
		game      = game,
	}

	ecs.world_freeze(world)

	loop := foundation.loop_start(
		foundation.Loop_Desc {
			user = &ctx,
			physics_step = physics_step,
			graphics_frame = graphics_frame,
			config_applied = config_applied,
			logger = logger,
		},
	)
	defer foundation.loop_stop(loop)

	last_log := time.tick_now()
	for !graphic.window_should_close(window) {
		{
			foundation.profile_scope("app.hot_reload")
			hot.reload_poll(&reload)
			hot.game_poll(game)
		}

		{
			foundation.profile_scope("app.wait_events")
			graphic.window_wait_events_timeout(MAIN_LOOP_TIMEOUT_SEC)
		}

		{
			foundation.profile_scope("app.pump")
			graphic.window_pump(window)
		}

		{
			foundation.profile_scope("app.tick")
			if time.duration_seconds(time.tick_diff(last_log, time.tick_now())) >= 1.0 {
				last_log = time.tick_now()
				frame := foundation.loop_frame_time(loop)
				tick := foundation.loop_tick_time(loop)
				log.infof("[DEBUG] frametime: %.2f ms | ticktime: %.2f µs", frame, tick)
			}
		}
	}
	return true
}
