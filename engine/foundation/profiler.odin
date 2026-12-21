package foundation

import spall "core:prof/spall"
import "core:fmt"
import "core:sync"

PROFILE_ENABLED :: #config(PROFILE, false)

PROFILE_BUFFER_SIZE :: spall.BUFFER_DEFAULT_SIZE

PROFILE_ARG_MAX :: 512

@(private)
_profile_ctx: spall.Context
@(private)
_profile_active: bool

@(thread_local)
_profile_buffer: spall.Buffer
@(thread_local)
_profile_buffer_ready: bool
@(thread_local)
_profile_named: bool
@(thread_local)
_profile_backing: []u8
@(thread_local)
_profile_scratch: [PROFILE_ARG_MAX]u8

profile_start :: proc(filename: string) {
	when PROFILE_ENABLED {
		if _profile_active {return}
		ctx, ok := spall.context_create(filename)
		if !ok {return}
		_profile_ctx = ctx
		_profile_active = true
		_profile_thread_buffer_init()
	}
}

profile_stop :: proc() {
	when PROFILE_ENABLED {
		if !_profile_active {return}
		if _profile_buffer_ready {
			spall.buffer_destroy(&_profile_ctx, &_profile_buffer)
			delete(_profile_backing)
			_profile_backing = nil
			_profile_buffer_ready = false
			_profile_named = false
		}
		spall.context_destroy(&_profile_ctx)
		_profile_active = false
	}
}

profile_process_name :: proc(name: string) {
	when PROFILE_ENABLED {
		if _profile_active && _profile_buffer_ready {
			spall._buffer_name_process(&_profile_ctx, &_profile_buffer, name)
		}
	}
}

@(private)
_profile_thread_buffer_init :: proc() {
	if !_profile_active || _profile_buffer_ready {return}
	_profile_backing = make([]u8, PROFILE_BUFFER_SIZE)
	_profile_buffer = spall.buffer_create(_profile_backing, u32(sync.current_thread_id()))
	_profile_buffer_ready = true
	_profile_named = false
}

profile_thread_ensure :: proc() {
	when PROFILE_ENABLED {
		_profile_thread_buffer_init()
	}
}

profile_thread_name :: proc(name: string) {
	when PROFILE_ENABLED {
		if !_profile_active || !_profile_buffer_ready || _profile_named {return}
		spall._buffer_name_thread(&_profile_ctx, &_profile_buffer, name)
		_profile_named = true
	}
}

profile_thread_name_id :: proc(prefix: string, id: int) {
	when PROFILE_ENABLED {
		if !_profile_active || !_profile_buffer_ready || _profile_named {return}
		text := fmt.bprintf(_profile_scratch[:], "%s.%d", prefix, id)
		spall._buffer_name_thread(&_profile_ctx, &_profile_buffer, text)
		_profile_named = true
	}
}

profile_thread_destroy :: proc() {
	when PROFILE_ENABLED {
		if !_profile_buffer_ready {return}
		if _profile_active {
			spall.buffer_destroy(&_profile_ctx, &_profile_buffer)
		}
		delete(_profile_backing)
		_profile_backing = nil
		_profile_buffer_ready = false
		_profile_named = false
	}
}

profile_thread_flush :: proc() {
	when PROFILE_ENABLED {
		if _profile_active && _profile_buffer_ready {
			spall.buffer_flush(&_profile_ctx, &_profile_buffer)
		}
	}
}

@(deferred_in=_profile_scope_end)
profile_scope :: #force_inline proc(name: string, args := "") {
	when PROFILE_ENABLED {
		if _profile_active && _profile_buffer_ready {
			spall._buffer_begin(&_profile_ctx, &_profile_buffer, name, args)
		}
	}
}

@(private)
_profile_scope_end :: #force_inline proc(name: string, args: string) {
	when PROFILE_ENABLED {
		if _profile_active && _profile_buffer_ready {
			spall._buffer_end(&_profile_ctx, &_profile_buffer)
		}
	}
}

@(deferred_in=_profile_scope_args_end)
profile_scope_args :: #force_inline proc(name, format: string, args: []any) {
	when PROFILE_ENABLED {
		if _profile_active && _profile_buffer_ready {
			text: string
			if format != "" {
				text = fmt.bprintf(_profile_scratch[:], format, ..args)
			}
			spall._buffer_begin(&_profile_ctx, &_profile_buffer, name, text)
		}
	}
}

@(private)
_profile_scope_args_end :: proc(name, format: string, args: []any) {
	when PROFILE_ENABLED {
		if _profile_active && _profile_buffer_ready {
			spall._buffer_end(&_profile_ctx, &_profile_buffer)
		}
	}
}

profile_mark :: #force_inline proc(name, format: string, args: []any) {
	when PROFILE_ENABLED {
		if _profile_active && _profile_buffer_ready {
			text: string
			if format != "" {
				text = fmt.bprintf(_profile_scratch[:], format, ..args)
			}
			spall._buffer_begin(&_profile_ctx, &_profile_buffer, name, text)
			spall._buffer_end(&_profile_ctx, &_profile_buffer)
		}
	}
}
