package ecs

Entity :: struct {
	index:      u32,
	generation: u32,
}

MAX_U32 :: u32(0xFFFFFFFF)

ENTITY_NONE :: Entity {
	index      = MAX_U32,
	generation = MAX_U32,
}
