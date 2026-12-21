package foundation

import "core:encoding/json"
import "core:log"
import "core:strings"
import "core:sync"

Algorithm :: enum {
	BRUTE_FORCE,
	OCTREE,
}

Gravity_Backend :: enum {
	CPU,
	GPU,
}

Mode :: enum {
	RANDOM,
	FILE,
}

Config :: struct {
	system_creation_mode:  Mode             `json:"system_creation_mode"`,
	num_objects:           int              `json:"num_objects"`,
	time:                  f32              `json:"time"`,
	filename:              string           `json:"filename"`,
	algorithm:             Algorithm        `json:"algorithm"`,
	gravity_backend:       Gravity_Backend  `json:"gravity_backend"`,
	theta:                 f32              `json:"theta"`,
	tree_rebuild_interval: f32              `json:"tree_rebuild_interval"`,
	max_depth:             int              `json:"max_depth"`,
	min_half_size:         f32              `json:"min_half_size"`,
	worker_threads:        int              `json:"worker_threads"`,
	auto_adjust:           bool             `json:"auto_adjust"`,
	target_tickrate:       f32              `json:"target_tickrate"`,
	theta_min:             f32              `json:"theta_min"`,
	theta_max:             f32              `json:"theta_max"`,
	hot_reload:            bool             `json:"hot_reload"`,
	hot_game:              bool             `json:"hot_game"`,
}

@(private)
_CONFIG_DEFAULTS: Config = {
	system_creation_mode  = .FILE,
	num_objects           = 998,
	time                  = 1000,
	filename              = "tierra.json",
	algorithm             = .BRUTE_FORCE,
	gravity_backend       = .CPU,
	theta                 = 0.5,
	tree_rebuild_interval = 50.0,
	max_depth             = 48,
	min_half_size         = 1e-4,
	worker_threads        = 8,
	auto_adjust           = false,
	target_tickrate       = 60.0,
	theta_min             = 0.2,
	theta_max             = 1.2,
	hot_reload            = ODIN_DEBUG,
	hot_game              = false,
}

@(private)
_config: Config = _CONFIG_DEFAULTS

config_get :: proc() -> ^Config {
	return &_config
}

@(private)
_config_filename_owned: bool

@(private)
_config_pending: Config
@(private)
_config_pending_ready: bool
@(private)
_config_pending_mutex: sync.Mutex

config_destroy :: proc() {
	if _config_filename_owned {
		delete(_config.filename)
		_config_filename_owned = false
	}
	_config = _CONFIG_DEFAULTS
	sync.lock(&_config_pending_mutex)
	if _config_pending_ready {
		delete(_config_pending.filename)
		_config_pending_ready = false
	}
	_config_pending = {}
	sync.unlock(&_config_pending_mutex)
}

config_load :: proc(path: string) -> ^Config {
	data, ok := read_entire_file(path)
	if !ok {
		log.warnf("[CONFIG] File not found: %s — using defaults", path)
		return &_config
	}
	cfg, parsed := config_parse(string(data))
	if !parsed {
		log.warnf("[CONFIG] Cannot parse %s — using defaults", path)
		return &_config
	}
	config_apply(cfg)
	log.infof("[CONFIG] Loaded configuration from %s", path)
	return &_config
}

config_parse :: proc(text: string) -> (result: Config, ok: bool) {
	result = _CONFIG_DEFAULTS
	result.filename = ""
	if err := json.unmarshal_string(text, &result); err != nil {
		log.warnf("[CONFIG] Cannot parse configuration: %v", err)
		config_destroy_value(&result)
		return {}, false
	}
	if result.filename == "" {
		result.filename = strings.clone(_CONFIG_DEFAULTS.filename)
	}
	return result, true
}

config_destroy_value :: proc(cfg: ^Config) {
	if cfg == nil {return}
	delete(cfg.filename)
	cfg.filename = ""
}

@(private)
config_apply :: proc(cfg: Config) {
	if _config_filename_owned {delete(_config.filename)}
	_config = cfg
	_config_filename_owned = true
}

config_reload_from_disk :: proc(path: string) -> bool {
	data, ok := read_entire_file(path)
	if !ok {
		log.warnf("[CONFIG] Reload: file not found: %s", path)
		return false
	}
	cfg, parsed := config_parse(string(data))
	if !parsed {
		log.errorf("[CONFIG] Reload: cannot parse %s; keeping the live config", path)
		return false
	}
	sync.lock(&_config_pending_mutex)
	if _config_pending_ready {delete(_config_pending.filename)}
	_config_pending = cfg
	_config_pending_ready = true
	sync.unlock(&_config_pending_mutex)
	return true
}

config_apply_pending :: proc() -> bool {
	sync.lock(&_config_pending_mutex)
	if !_config_pending_ready {
		sync.unlock(&_config_pending_mutex)
		return false
	}
	next := _config_pending
	_config_pending = {}
	_config_pending_ready = false
	sync.unlock(&_config_pending_mutex)

	if next.system_creation_mode != _config.system_creation_mode ||
	   next.num_objects != _config.num_objects ||
	   next.filename != _config.filename ||
	   next.algorithm != _config.algorithm ||
	   next.gravity_backend != _config.gravity_backend ||
	   next.worker_threads != _config.worker_threads {
		log.warnf(
			"[CONFIG] Reload changed restart-only fields (scene/algorithm/backend/threads); they apply on the next launch",
		)
	}
	config_apply(next)
	return true
}
