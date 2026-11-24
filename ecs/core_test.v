module ecs

fn test_core_registry_m5_ids() {
	r := core_registry()!
	assert dynamics_id == u16(3) && collider_id == u16(4) && wall_id == u16(5)
	assert r.component(dynamics_id)?.name == 'Dynamics'
	assert r.component(collider_id)?.name == 'Collider'
	assert r.component(wall_id)?.name == 'Wall'
	sp := r.component(sprite_id)?
	assert sp.fields.map(it.name) == ['size', 'r', 'g', 'b', 'h', 'shape']
	assert sp.fields[4].unit == 'm' && sp.fields[4].max == 1000
	assert sp.fields[5].min == 0 && sp.fields[5].max == 1
}
