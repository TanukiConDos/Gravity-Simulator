package graphic

import gfx "engine:graphics/shared"
import vk "engine:graphics/backend"

Window :: struct {
	internal: ^vk.Window,
}

Window_Spec :: struct {
	title:  string,
	width:  i32,
	height: i32,
}

window_init :: proc(spec: Window_Spec) -> (result: ^Window, ok: bool) {
	native, native_ok := vk.window_init(spec.width, spec.height, spec.title)
	if !native_ok {return nil, false}

	self := new(Window)
	self.internal = native
	return self, true
}

window_destroy :: proc(self: ^Window) {
	if self == nil {return}
	if self.internal != nil {vk.window_destroy(self.internal); self.internal = nil}
	free(self)
}

window_should_close :: proc(self: ^Window) -> bool {
	if self == nil || self.internal == nil {return true}
	return vk.window_should_close(self.internal)
}

window_wait_events_timeout :: proc(seconds: f64) {
	vk.window_wait_events_timeout(seconds)
}

window_pump :: proc(self: ^Window) {
	if self == nil || self.internal == nil {return}
	vk.window_pump(self.internal)
}

window_input :: proc(self: ^Window) -> ^gfx.Input_State {
	if self == nil || self.internal == nil {return nil}
	return &self.internal.input
}
