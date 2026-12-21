package vk

import "core:dynlib"
import "core:log"
import "core:sync"

@(private)
_g_vulkan_loader: dynlib.Library

@(private)
_g_vk_get_instance_proc_addr: rawptr

@(private)
_g_vulkan_loader_mutex: sync.Mutex

@(private)
_load_vulkan_loader :: proc() -> (rawptr, bool) {
	sync.lock(&_g_vulkan_loader_mutex)
	defer sync.unlock(&_g_vulkan_loader_mutex)

	if _g_vk_get_instance_proc_addr != nil {return _g_vk_get_instance_proc_addr, true}

	names: []string
	when ODIN_OS == .Windows {
		names = {"vulkan-1.dll"}
	} else when ODIN_OS == .Darwin {
		names = {"libvulkan.1.dylib", "libvulkan.dylib", "libMoltenVK.dylib"}
	} else {
		names = {"libvulkan.so.1", "libvulkan.so"}
	}

	for name in names {
		library, loaded := dynlib.load_library(name, allocator = context.allocator)
		if !loaded {continue}
		address, found := dynlib.symbol_address(library, "vkGetInstanceProcAddr", context.allocator)
		if !found {
			dynlib.unload_library(library)
			continue
		}
		_g_vulkan_loader = library
		_g_vk_get_instance_proc_addr = address
		log.debugf("[VULKAN]     Loaded Vulkan loader %s", name)
		return address, true
	}

	log.errorf("[VULKAN]     Cannot load a Vulkan loader library")
	return nil, false
}
