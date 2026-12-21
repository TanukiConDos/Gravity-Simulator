package tests

import foundation "engine:foundation"
import "core:log"
import "core:testing"

@(test)
test_config_parse_partial_keeps_defaults :: proc(t: ^testing.T) {
	cfg, ok := foundation.config_parse(
		`{
			"algorithm": "OCTREE",
			"gravity_backend": "GPU",
			"num_objects": 42,
			"theta": 0.75,
			"auto_adjust": true
		}`,
	)
	testing.expect(t, ok)
	defer foundation.config_destroy_value(&cfg)

	testing.expect_value(t, cfg.algorithm, foundation.Algorithm.OCTREE)
	testing.expect_value(t, cfg.gravity_backend, foundation.Gravity_Backend.GPU)
	testing.expect_value(t, cfg.num_objects, 42)
	testing.expect_value(t, cfg.theta, f32(0.75))
	testing.expect_value(t, cfg.auto_adjust, true)
	testing.expect_value(t, cfg.system_creation_mode, foundation.Mode.FILE)
	testing.expect_value(t, cfg.filename, "tierra.json")
	testing.expect_value(t, cfg.max_depth, 48)
	testing.expect_value(t, cfg.worker_threads, 8)
	testing.expect_value(t, cfg.hot_game, false)
}

@(test)
test_config_parse_all_fields_and_unknown_fields :: proc(t: ^testing.T) {
	cfg, ok := foundation.config_parse(
		`{
			"system_creation_mode": "RANDOM",
			"num_objects": 7,
			"time": 12.5,
			"filename": "custom.json",
			"algorithm": "BRUTE_FORCE",
			"gravity_backend": "CPU",
			"theta": 0.4,
			"tree_rebuild_interval": 25,
			"max_depth": 12,
			"min_half_size": 0.01,
			"worker_threads": 4,
			"auto_adjust": true,
			"target_tickrate": 30,
			"theta_min": 0.1,
			"theta_max": 1.0,
			"hot_reload": false,
			"hot_game": true,
			"unknown": {"nested": [1, 2, 3]}
		}`,
	)
	testing.expect(t, ok)
	defer foundation.config_destroy_value(&cfg)

	testing.expect_value(t, cfg.system_creation_mode, foundation.Mode.RANDOM)
	testing.expect_value(t, cfg.num_objects, 7)
	testing.expect_value(t, cfg.time, f32(12.5))
	testing.expect_value(t, cfg.filename, "custom.json")
	testing.expect_value(t, cfg.algorithm, foundation.Algorithm.BRUTE_FORCE)
	testing.expect_value(t, cfg.gravity_backend, foundation.Gravity_Backend.CPU)
	testing.expect_value(t, cfg.theta, f32(0.4))
	testing.expect_value(t, cfg.tree_rebuild_interval, f32(25))
	testing.expect_value(t, cfg.max_depth, 12)
	testing.expect_value(t, cfg.min_half_size, f32(0.01))
	testing.expect_value(t, cfg.worker_threads, 4)
	testing.expect_value(t, cfg.auto_adjust, true)
	testing.expect_value(t, cfg.target_tickrate, f32(30))
	testing.expect_value(t, cfg.theta_min, f32(0.1))
	testing.expect_value(t, cfg.theta_max, f32(1.0))
	testing.expect_value(t, cfg.hot_reload, false)
	testing.expect_value(t, cfg.hot_game, true)
}

@(test)
test_config_parse_rejects_invalid_json :: proc(t: ^testing.T) {
	broken := []string{
		`{"num_objects": 12`,
		`{"num_objects": "many"}`,
		`{"auto_adjust": "true"}`,
		`{"filename": "kept-on-error.json", "max_depth": "deep"}`,
		`[]`,
	}
	previous_logger := context.logger
	context.logger = log.nil_logger()
	defer {context.logger = previous_logger}
	for text in broken {
		cfg, ok := foundation.config_parse(text)
		testing.expectf(t, !ok, "should reject %s", text)
		foundation.config_destroy_value(&cfg)
	}
}

@(test)
test_config_parse_filename_defaults_and_cleanup :: proc(t: ^testing.T) {
	absent, absent_ok := foundation.config_parse(`{"theta": 0.5}`)
	testing.expect(t, absent_ok)
	testing.expect_value(t, absent.filename, "tierra.json")
	foundation.config_destroy_value(&absent)
	testing.expect_value(t, absent.filename, "")

	empty, empty_ok := foundation.config_parse(`{"filename": ""}`)
	testing.expect(t, empty_ok)
	testing.expect_value(t, empty.filename, "tierra.json")
	foundation.config_destroy_value(&empty)

	custom, custom_ok := foundation.config_parse(`{"filename": "scene.json"}`)
	testing.expect(t, custom_ok)
	testing.expect_value(t, custom.filename, "scene.json")
	foundation.config_destroy_value(&custom)
	testing.expect_value(t, custom.filename, "")
}
