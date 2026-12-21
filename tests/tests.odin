package tests

import physics "engine:physics"
import ecs "engine:ecs"
import foundation "engine:foundation"
import "core:log"
import "core:math"
import "core:math/rand"
import "core:slice"
import "core:sync"
import "core:testing"

@(test)
test_octtree_create :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 100, 5)
	physics.body_spawn(w, {-100, 0, 0}, {0, 0, 0}, 100, 5)

	bodies := ecs.world_pool(w, physics.Body).dense[:]
	tree := physics.octtree_create(physics.body_view(w), 0.5)
	testing.expect(t, tree != nil)
	testing.expect(t, len(tree.nodes) > 0)
	testing.expect(t, len(tree.order) == len(bodies))
	physics.octtree_destroy(tree)
}

@(test)
test_octtree_depth_cap :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 100, 5)
	physics.body_spawn(w, {-100, 0, 0}, {0, 0, 0}, 100, 5)

	view := physics.body_view(w)
	shallow := physics.octtree_create(view, 0.5, 1, physics.DEFAULT_MIN_HALF_SIZE)
	testing.expect(t, shallow.max_depth == 1)
	testing.expect(t, shallow.max_leaf_depth <= 1)
	testing.expect(t, shallow.node_count > 0)
	physics.octtree_destroy(shallow)

	clamped := physics.octtree_create(view, 0.5, 999, physics.DEFAULT_MIN_HALF_SIZE)
	testing.expect(t, clamped.max_depth == physics.MAX_DEPTH_CAP)
	physics.octtree_destroy(clamped)

	defaulted := physics.octtree_create(view, 0.5, 0, physics.DEFAULT_MIN_HALF_SIZE)
	testing.expect(t, defaulted.max_depth == physics.DEFAULT_MAX_DEPTH)
	physics.octtree_destroy(defaulted)
}

@(test)
test_physics_init_defaults :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)

	physics.physics_init(w, foundation.Config{})
	state := physics.physics_state(w)
	testing.expect_value(t, state.max_depth, physics.DEFAULT_MAX_DEPTH)
	testing.expect(t, state.min_half > 0, "min_half must fall back to a positive default")
}

@(test)
test_octtree_force :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	object_b := physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 100, 5)

	tree := physics.octtree_create(physics.body_view(w), 0.5)
	physics.octtree_calc_force(tree, object_b.index, 16.0)

	velocity := ecs.world_get(w, object_b, physics.Velocity)
	testing.expect(t, velocity != nil)
	testing.expect(t, velocity.x != 0 || velocity.y != 0 || velocity.z != 0)
	physics.octtree_destroy(tree)
}

@(test)
test_brute_force :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	object_b := physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 100, 5)

	config := foundation.Config {
		algorithm = .BRUTE_FORCE,
	}
	physics.physics_init(w, config)
	s := ecs.scheduler_create()
	defer ecs.scheduler_destroy(s)
	physics.physics_register_systems(s)
	_ = ecs.scheduler_finalize(s)

	ecs.scheduler_run(s, .PHYSICS, w, 16.0)

	acceleration := ecs.world_get(w, object_b, physics.Acceleration)
	testing.expect(t, acceleration != nil)
	testing.expect(
		t,
		acceleration.x != 0 || acceleration.y != 0 || acceleration.z != 0,
	)
}

@(test)
test_octree_collision :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	a := physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	b := physics.body_spawn(w, {12, 0, 0}, {0, 0, 0}, 100, 5)

	config := foundation.Config {
		algorithm = .OCTREE,
		theta     = 0.5,
	}
	physics.physics_init(w, config)
	s := ecs.scheduler_create()
	defer ecs.scheduler_destroy(s)
	physics.physics_register_systems(s)
	_ = ecs.scheduler_finalize(s)

	pa := ecs.world_get(w, a, physics.Position)
	pb := ecs.world_get(w, b, physics.Position)
	before := pb.x - pa.x
	ecs.scheduler_run(s, .PHYSICS, w, 0.0)
	after := pb.x - pa.x
	testing.expect(t, after > before, "overlapping bodies should separate")
	testing.expectf(t, after > 14.9 && after < 15.1, "expected ~15, got %v", after)
}

@(private)
_BruteCollisionScene :: struct {
	n:      int,
	spread: f32,
	rmin:   f32,
	rmax:   f32,
	seed:   u64,
}

@(test)
test_brute_collision_parallel_matches_serial :: proc(t: ^testing.T) {
	foundation.job_system_init(&foundation.default_job_system, 4)
	defer foundation.job_system_destroy(&foundation.default_job_system)

	scenes := []_BruteCollisionScene {
		{n = 180, spread = 30, rmin = 1, rmax = 4, seed = 9001},
		{n = 220, spread = 14, rmin = 1, rmax = 3, seed = 4242},
		{n = 64, spread = 20, rmin = 1, rmax = 2, seed = 7},
	}

	for scene in scenes {
		w := ecs.world_create()
		defer ecs.world_destroy(w)
		rand.reset_u64(scene.seed)
		for _ in 0 ..< scene.n {
			physics.body_spawn(
				w,
				{
					rand.float32_range(-scene.spread, scene.spread),
					rand.float32_range(-scene.spread, scene.spread),
					rand.float32_range(-scene.spread, scene.spread),
				},
				{0, 0, 0},
				f64(rand.float32_range(1, 5)),
				rand.float32_range(scene.rmin, scene.rmax),
			)
		}

		view := physics.body_view(w)
		bodies := view.bodies

		ref_pos := make([]physics.Position, len(view.position))
		defer delete(ref_pos)
		copy(ref_pos, view.position)
		ref_radius := make([]physics.Radius, len(view.radius))
		defer delete(ref_radius)
		copy(ref_radius, view.radius)
		ref_mass := make([]physics.Mass, len(view.mass))
		defer delete(ref_mass)
		copy(ref_mass, view.mass)

		for ii in 0 ..< len(bodies) {
			a := bodies[ii]
			for jj in ii + 1 ..< len(bodies) {
				b := bodies[jj]
				dir := physics.Vec3(ref_pos[b]) - physics.Vec3(ref_pos[a])
				dist_sq := dir.x * dir.x + dir.y * dir.y + dir.z * dir.z
				radius_sum := f32(ref_radius[a]) + f32(ref_radius[b])
				if dist_sq >= radius_sum * radius_sum || dist_sq <= 0.000001 {continue}
				dist := math.sqrt_f32(dist_sq)
				normal := dir / dist
				overlap := radius_sum - dist
				total_mass := f32(f64(ref_mass[a]) + f64(ref_mass[b]))
				if total_mass == 0 {continue}
				ref_pos[a] = physics.Position(
					physics.Vec3(ref_pos[a]) - normal * (overlap * f32(ref_mass[b]) / total_mass),
				)
				ref_pos[b] = physics.Position(
					physics.Vec3(ref_pos[b]) + normal * (overlap * f32(ref_mass[a]) / total_mass),
				)
			}
		}

		physics.physics_init(w, foundation.Config{algorithm = .BRUTE_FORCE})
		s := ecs.scheduler_create()
		defer ecs.scheduler_destroy(s)
		physics.physics_register_systems(s)
		_ = ecs.scheduler_finalize(s)
		ecs.scheduler_run(s, .PHYSICS, w, 0.0)

		after := physics.body_view(w)
		for e in bodies {
			got := physics.Vec3(after.position[e])
			want := physics.Vec3(ref_pos[e])
			testing.expectf(
				t,
				got == want,
				"scene seed=%v: body %d differs: %v vs %v",
				scene.seed,
				e,
				got,
				want,
			)
		}
	}
}

@(test)
test_octree_force_collect_equivalence :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	rand.reset_u64(7)
	for _ in 0 ..< 300 {
		physics.body_spawn(
			w,
			{
				rand.float32_range(-100, 100),
				rand.float32_range(-100, 100),
				rand.float32_range(-100, 100),
			},
			{0, 0, 0},
			f64(rand.float32_range(1, 10)),
			rand.float32_range(1, 6),
		)
	}

	view := physics.body_view(w)
	n := len(view.bodies)

	max_radius: f32
	for idx in view.bodies {
		r := f32(view.radius[idx])
		if r > max_radius {max_radius = r}
	}

	tree := physics.octtree_create(view, 0.5)
	defer physics.octtree_destroy(tree)

	expected := make([dynamic]physics.Contact, 0, 128)
	defer delete(expected)
	scratch := make([]u32, n)
	defer delete(scratch)
	for a in view.bodies {
		count := 0
		physics.octtree_collect_nearby(
			tree,
			physics.Vec3(view.position[a]),
			f32(view.radius[a]) + max_radius,
			scratch,
			&count,
		)
		for j in 0 ..< count {
			b := scratch[j]
			if b <= a {continue}
			dir := physics.Vec3(view.position[b]) - physics.Vec3(view.position[a])
			dist_sq := dir.x * dir.x + dir.y * dir.y + dir.z * dir.z
			radius_sum := f32(view.radius[a]) + f32(view.radius[b])
			if dist_sq < radius_sum * radius_sum && dist_sq > 0.000001 {
				append(&expected, physics.Contact{a = a, b = b})
			}
		}
	}
	slice.sort_by(expected[:], _contact_less)

	vel := make([]physics.Vec3, n)
	defer delete(vel)
	contacts := make([dynamic]physics.Contact, 0, 128)
	defer delete(contacts)
	mutex: sync.Mutex

	for theta in ([]f32{0.2, 0.5, 0.8, 1.2}) {
		tree.theta = theta

		for idx in view.bodies {view.velocity[idx] = physics.Velocity{0, 0, 0}}
		for idx in view.bodies {physics.octtree_calc_force(tree, idx, 1.0)}
		for i in 0 ..< n {vel[i] = physics.Vec3(view.velocity[view.bodies[i]])}

		for idx in view.bodies {view.velocity[idx] = physics.Velocity{0, 0, 0}}
		clear(&contacts)
		for idx in view.bodies {
			physics.octtree_calc_force_and_collect(
				tree,
				idx,
				1.0,
				&contacts,
				&mutex,
			)
		}
		for i in 0 ..< n {
			got := physics.Vec3(view.velocity[view.bodies[i]])
			testing.expectf(
				t,
				got == vel[i],
				"theta=%v: gravity differs at body %d: %v vs %v",
				theta,
				i,
				got,
				vel[i],
			)
		}

		slice.sort_by(contacts[:], _contact_less)
		testing.expectf(
			t,
			len(contacts) == len(expected),
			"theta=%v: contact count %d != %d",
			theta,
			len(contacts),
			len(expected),
		)
		for i in 0 ..< min(len(contacts), len(expected)) {
			testing.expectf(
				t,
				contacts[i] == expected[i],
				"theta=%v: contact %d differs: %v vs %v",
				theta,
				i,
				contacts[i],
				expected[i],
			)
		}
	}
}

@(private)
_contact_less :: proc(x, y: physics.Contact) -> bool {
	if x.a != y.a {return x.a < y.a}
	return x.b < y.b
}

@(test)
test_physics_parallel_wave :: proc(t: ^testing.T) {
	foundation.job_system_init(&foundation.default_job_system, 1)
	defer foundation.job_system_destroy(&foundation.default_job_system)

	w := ecs.world_create()
	defer ecs.world_destroy(w)
	rand.reset_u64(11)
	for _ in 0 ..< 1000 {
		physics.body_spawn(
			w,
			{
				rand.float32_range(-1e10, 1e10),
				rand.float32_range(-1e10, 1e10),
				rand.float32_range(-1e10, 1e10),
			},
			{0, 0, 0},
			6e27,
			12371e3,
		)
	}
	config := foundation.Config {
		algorithm             = .OCTREE,
		theta                 = 0.5,
		tree_rebuild_interval = 0,
		max_depth             = 48,
		min_half_size         = 1e-4,
		worker_threads        = 1,
	}
	physics.physics_init(w, config)

	s := ecs.scheduler_create(&foundation.default_job_system)
	defer ecs.scheduler_destroy(s)
	physics.physics_register_systems(s)
	_ = ecs.scheduler_finalize(s)

	for _ in 0 ..< 100 {
		if !ecs.scheduler_run(s, .PHYSICS, w, 0.016) {
			testing.expectf(t, false, "physics phase failed")
			return
		}
	}
	testing.expect(t, true, "parallel physics phase ran")
}

@(test)
test_body_components :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	e := physics.body_spawn(w, {1, 2, 3}, {4, 5, 6}, 1000, 10)

	mass := ecs.world_get(w, e, physics.Mass)
	radius := ecs.world_get(w, e, physics.Radius)
	position := ecs.world_get(w, e, physics.Position)
	velocity := ecs.world_get(w, e, physics.Velocity)

	testing.expect(t, mass != nil && f64(mass^) == 1000)
	testing.expect(t, radius != nil && f32(radius^) == 10)
	testing.expect(t, position != nil && position.x == 1 && position.z == 3)
	testing.expect(t, velocity != nil && velocity.y == 5 && velocity.z == 6)
}

@(test)
test_adaptive_decide :: proc(t: ^testing.T) {
	theta := f32(0.5)
	theta_min := f32(0.2)
	theta_max := f32(1.2)

	new_theta, adapted := physics.adaptive_decide(20.0, 10.0, theta, theta_min, theta_max)
	testing.expect(t, adapted, "over budget should adapt")
	testing.expect(t, new_theta > theta, "over budget should raise theta")
	testing.expect(t, new_theta <= theta_max, "theta capped at theta_max")

	new_theta, adapted = physics.adaptive_decide(20.0, 10.0, theta_max, theta_min, theta_max)
	testing.expect(t, !adapted, "over budget with theta pinned should not adapt")

	new_theta, adapted = physics.adaptive_decide(5.0, 10.0, theta, theta_min, theta_max)
	testing.expect(t, adapted, "under budget should adapt")
	testing.expect(t, new_theta < theta, "under budget should lower theta")
	testing.expect(t, new_theta >= theta_min, "theta floored at theta_min")

	new_theta, adapted = physics.adaptive_decide(5.0, 10.0, theta_min, theta_min, theta_max)
	testing.expect(t, !adapted, "under budget with theta at min should not adapt")

	new_theta, adapted = physics.adaptive_decide(10.5, 10.0, theta, theta_min, theta_max)
	testing.expect(t, !adapted, "within deadband should not adapt")
	testing.expect(t, new_theta == theta, "theta unchanged within deadband")
}

@(test)
test_adaptive_tree_stale :: proc(t: ^testing.T) {
	leaf_half := f32(1e8)
	testing.expect(t, !physics.adaptive_tree_stale(f32(1e20), leaf_half, 0), "no rebuild before min updates")
	testing.expect(t, !physics.adaptive_tree_stale(f32(1e20), leaf_half, 1), "no rebuild before min updates (1)")
	testing.expect(t, !physics.adaptive_tree_stale(0, leaf_half, 5), "no rebuild when nothing moved")
	threshold := 0.5 * leaf_half
	threshold_sq := threshold * threshold
	testing.expect(t, physics.adaptive_tree_stale(threshold_sq * 1.5, leaf_half, 5), "rebuild when drift exceeds threshold")
	testing.expect(t, !physics.adaptive_tree_stale(threshold_sq * 0.5, leaf_half, 5), "no rebuild when drift under threshold")
}

@(private)
_failing_submit :: proc(user: rawptr, w: ^ecs.World, bodies: []u32, seconds: f64) -> bool {
	return false
}

@(private)
_failing_finish :: proc(
	user: rawptr,
	w: ^ecs.World,
	bodies: []u32,
	contacts: ^[dynamic]physics.Contact,
) -> bool {
	return false
}

@(private)
_ok_submit :: proc(user: rawptr, w: ^ecs.World, bodies: []u32, seconds: f64) -> bool {
	return true
}

@(private)
_finite3 :: proc(v: physics.Vec3) -> bool {
	return !math.is_nan(v.x) && !math.is_inf(v.x) &&
	       !math.is_nan(v.y) && !math.is_inf(v.y) &&
	       !math.is_nan(v.z) && !math.is_inf(v.z)
}

@(test)
test_gravity_solver_fallback :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	object_b := physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 100, 5)

	physics.physics_init(w, foundation.Config{algorithm = .BRUTE_FORCE})
	physics.physics_set_gravity_solver(w, {submit = _failing_submit, finish = _failing_finish})
	s := ecs.scheduler_create()
	defer ecs.scheduler_destroy(s)
	physics.physics_register_systems(s)
	_ = ecs.scheduler_finalize(s)

	previous_logger := context.logger
	context.logger = log.nil_logger()
	ecs.scheduler_run(s, .PHYSICS, w, 16.0)
	context.logger = previous_logger

	acceleration := ecs.world_get(w, object_b, physics.Acceleration)
	testing.expect(t, acceleration != nil)
	testing.expect(
		t,
		acceleration.x != 0 || acceleration.y != 0 || acceleration.z != 0,
		"CPU fallback should still solve gravity",
	)
	testing.expect(
		t,
		physics.physics_state(w).gravity_solver.submit == nil,
		"a failed solver should be uninstalled",
	)
}

@(test)
test_gravity_solver_nil_finish_falls_back :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	object_b := physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 100, 5)

	physics.physics_init(w, foundation.Config{algorithm = .BRUTE_FORCE})
	physics.physics_set_gravity_solver(w, {submit = _ok_submit, finish = nil})
	s := ecs.scheduler_create()
	defer ecs.scheduler_destroy(s)
	physics.physics_register_systems(s)
	_ = ecs.scheduler_finalize(s)

	previous_logger := context.logger
	context.logger = log.nil_logger()
	ecs.scheduler_run(s, .PHYSICS, w, 16.0)
	context.logger = previous_logger

	testing.expect(
		t,
		physics.physics_state(w).gravity_solver.submit == nil,
		"an unfinishable solver should be uninstalled",
	)
	acceleration := ecs.world_get(w, object_b, physics.Acceleration)
	testing.expect(t, acceleration != nil)
	testing.expect(
		t,
		acceleration.x != 0 || acceleration.y != 0 || acceleration.z != 0,
		"CPU fallback should still solve gravity",
	)
}

@(test)
test_octree_cpu_fallback_rebuilds_stale_tree :: proc(t: ^testing.T) {
	w := ecs.world_create()
	defer ecs.world_destroy(w)
	physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 1000, 10)
	physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 100, 5)
	physics.body_spawn(w, {-100, 0, 0}, {0, 0, 0}, 100, 5)

	physics.physics_init(
		w,
		foundation.Config{algorithm = .OCTREE, theta = 0.5, tree_rebuild_interval = 1000},
	)
	s := ecs.scheduler_create()
	defer ecs.scheduler_destroy(s)
	physics.physics_register_systems(s)
	_ = ecs.scheduler_finalize(s)

	ecs.scheduler_run(s, .PHYSICS, w, 0.016)
	state := physics.physics_state(w)
	testing.expect(t, state.tree != nil)
	testing.expect_value(t, state.tree_body_count, 3)
	rebuilds_before := state.rebuild_count

	physics.body_spawn(w, {0, 100, 0}, {0, 0, 0}, 100, 5)
	physics.physics_set_gravity_solver(
		w,
		{submit = _ok_submit, finish = _failing_finish, finish_at_collision = true},
	)

	previous_logger := context.logger
	context.logger = log.nil_logger()
	physics.physics_system_gravity(w, 0.016)
	physics.physics_finish_gravity(w)
	context.logger = previous_logger

	testing.expect(
		t,
		physics.physics_state(w).gravity_solver.submit == nil,
		"failed solver should be uninstalled",
	)
	testing.expect_value(t, state.tree_body_count, 4)
	testing.expect_value(t, state.tree_revision, w.revision)
	testing.expect_value(t, state.rebuild_count, rebuilds_before + 1)
	testing.expect_value(t, len(state.tree.order), 4)
}

@(test)
test_zero_mass_interactions_stay_finite :: proc(t: ^testing.T) {
	algorithms := []foundation.Algorithm{.BRUTE_FORCE, .OCTREE}
	for algorithm in algorithms {
		w := ecs.world_create()
		physics.body_spawn(w, {0, 0, 0}, {0, 0, 0}, 0, 10)
		physics.body_spawn(w, {5, 0, 0}, {0, 0, 0}, 0, 10)
		physics.body_spawn(w, {100, 0, 0}, {0, 0, 0}, 1000, 5)
		physics.body_spawn(w, {-100, 0, 0}, {0, 0, 0}, 100, 5)

		physics.physics_init(w, foundation.Config{algorithm = algorithm, theta = 0.5})
		s := ecs.scheduler_create()
		physics.physics_register_systems(s)
		_ = ecs.scheduler_finalize(s)

		previous_logger := context.logger
		context.logger = log.nil_logger()
		for _ in 0 ..< 5 {
			ecs.scheduler_run(s, .PHYSICS, w, 0.016)
		}
		context.logger = previous_logger

		view := physics.body_view(w)
		for idx in view.bodies {
			p := physics.Vec3(view.position[idx])
			v := physics.Vec3(view.velocity[idx])
			testing.expectf(
				t,
				_finite3(p),
				"algorithm=%v body %d position is not finite: %v",
				algorithm,
				idx,
				p,
			)
			testing.expectf(
				t,
				_finite3(v),
				"algorithm=%v body %d velocity is not finite: %v",
				algorithm,
				idx,
				v,
			)
		}
		ecs.scheduler_destroy(s)
		ecs.world_destroy(w)
	}
}
