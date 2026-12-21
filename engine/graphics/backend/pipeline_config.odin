package vk

import "vendor:vulkan"

Shader_Spec :: struct {
	job: string,
}

@(private)
Vertex_Buffer_Spec :: struct {
	binding:    u32,
	input_rate: vulkan.VertexInputRate,
	type:       typeid,
}

@(private)
Fixed_State :: struct {
	topology:       vulkan.PrimitiveTopology,
	polygon_mode:   vulkan.PolygonMode,
	cull_mode:      vulkan.CullModeFlags,
	front_face:     vulkan.FrontFace,
	line_width:     f32,
	samples:        vulkan.SampleCountFlags,
	depth_test:     bool,
	depth_write:    bool,
	depth_compare:  vulkan.CompareOp,
	blend_enable:   bool,
	dynamic_states: []vulkan.DynamicState,
}

@(private)
Pipeline_Config :: struct {
	shaders:        []Shader_Spec,
	vertex_buffers: []Vertex_Buffer_Spec,
	fixed:          Fixed_State,
}

Compute_Config :: struct {
	shaders: []Shader_Spec,
}
