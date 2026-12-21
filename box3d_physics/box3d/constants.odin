package box3d

// The constants of Box3D's constants.h and base.h. The bindings only support single precision
// (BOX3D_DOUBLE_PRECISION off) and B3_MAX_MANIFOLD_POINTS, B3_MAX_WORLDS, B3_SPECULATIVE_DISTANCE and
// B3_GYROSCOPIC_ITERATIONS at their default values, because the library is built with them.

// This is used to indicate null for interfaces that work with indices instead of pointers
NULL_INDEX :: -1

// Starting value of the djb2 hash used by Hash
HASH_INIT :: 5381

// Maximum parallel workers. Used for some fixed size arrays.
MAX_WORKERS :: 32

// Maximum number of tasks queued per world step. EnqueueTaskCallback will never be called
// more than this per world step. This is related to MAX_WORKERS. With 32 workers,
// the maximum observed task count is 130. This allows an external task system to use a fixed
// size array for Box3D task, which may help with creating stable user task pointers.
MAX_TASKS :: 256

// Maximum number of colors in the constraint graph. Constraints that cannot
// find a color are added to the overflow set which are solved single-threaded.
// The compound barrel benchmark has minor overflow with 24 colors
GRAPH_COLOR_COUNT :: 24

// Minimum contact point friction weight, lower bound for speculative points. Made small
// enough to be washed away by weights that hit 1.
MIN_FRICTION_WEIGHT :: 1e-10

// Maximum number of simultaneous worlds that can be allocated
MAX_WORLDS :: 128

// The maximum rotation of a body per time step. This limit is very large and is used
// to prevent numerical problems. You shouldn't need to adjust this.
// @warning increasing this to 0.5 * PI or greater will break continuous collision.
MAX_ROTATION :: 0.25 * PI

// Contact recycling world angle threshold. For performance this value
// is cos(angle/2)^2. This value corresponds to 10 degrees.
CONTACT_RECYCLE_ANGULAR_DISTANCE :: 0.99240388

// Per-shape AABB margin is a fraction of the shape extent (capped by MAX_AABB_MARGIN).
// Small shapes get small margins; large shapes are clamped to the cap.
AABB_MARGIN_FRACTION :: 0.125

// The time that a body must be still before it will go to sleep. In seconds.
TIME_TO_SLEEP :: 0.5

// The maximum number of restitution iterations. Needed to avoid a solver overflow.
MAX_RESTITUTION_ITERATIONS :: 63

// The maximum number of contact manifolds between shape pairs. Excess manifolds are dropped using heuristics until
// this number is reached. Culling can lead to contact dither across time steps. Contact recycling mitigates the
// dithering.
MAX_MANIFOLDS :: 8

// The maximum number of contact points between two touching shapes.
// WARNING: this must match the value the library was compiled with (default 4), see GetMaxManifoldPoints.
MAX_MANIFOLD_POINTS :: 4

// The number of iterations for gyroscopic torques.
GYROSCOPIC_ITERATIONS :: 1

// The maximum number of convex hull vertices. This is fixed for performance reasons.
MAX_HULL_VERTICES :: 128

// The maximum number of convex hull faces.
MAX_HULL_FACES :: 128

// The maximum number of convex hull edges. Full edges, not half-edges.
MAX_HULL_EDGES :: 128

// Relative tolerance used to determine if two edges are parallel.
PARALLEL_EDGE_TOL :: 0.005

// The maximum number points to use for shape cast proxies (swept point cloud).
MAX_SHAPE_CAST_POINTS :: MAX_HULL_VERTICES

// These generous limits allow for easy hashing. See b3ShapePairKey.
SHAPE_POWER      :: 22
CHILD_POWER      :: 64 - 2 * SHAPE_POWER
MAX_SHAPES       :: 1 << SHAPE_POWER
MAX_CHILD_SHAPES :: 1 << CHILD_POWER

// The constants below depend on the length units, see SetLengthUnitsPerMeter. They are procedures
// because the unit scale is set at run time.

// Used to detect bad values. In float mode positions greater than about 16km have precision
// problems, so 100km is a safe limit.
@(require_results)
HUGE :: proc "c" () -> f32 {
	return 1.0e5 * GetLengthUnitsPerMeter()
}

// A small length used as a collision and constraint tolerance. Usually it is
// chosen to be numerically significant, but visually insignificant. In meters.
// @warning modifying this can have a significant impact on stability
@(require_results)
LINEAR_SLOP :: proc "c" () -> f32 {
	return 0.005 * GetLengthUnitsPerMeter()
}

// The minimum length of a capsules. Very short capsules should be created as spheres
// to avoid numerical problems.
@(require_results)
MIN_CAPSULE_LENGTH :: proc "c" () -> f32 {
	return LINEAR_SLOP()
}

// The distance between shapes where they are considered overlapped. This is needed
// because GJK may return small positive values for overlapped shapes in degenerate
// configurations.
@(require_results)
OVERLAP_SLOP :: proc "c" () -> f32 {
	return 0.1 * LINEAR_SLOP()
}

// @warning modifying this can have a significant impact on performance and stability
@(require_results)
SPECULATIVE_DISTANCE :: proc "c" () -> f32 {
	return 4.0 * LINEAR_SLOP()
}

// The rest offset is used for mesh contact to reduce ghost collisions and assist with CCD.
// The rest offset adjusts the contact point separation value, making the solver push the shapes
// apart by this distance.
// Must be at least LINEAR_SLOP and less than SPECULATIVE_DISTANCE.
@(require_results)
MESH_REST_OFFSET :: proc "c" () -> f32 {
	return 1.0 * LINEAR_SLOP()
}

// The default contact recycling distance.
@(require_results)
CONTACT_RECYCLE_DISTANCE :: proc "c" () -> f32 {
	return 10.0 * LINEAR_SLOP()
}

// This is used to fatten AABBs in the dynamic tree. This allows proxies
// to move by a small amount without triggering a tree adjustment. This is in meters.
// @warning modifying this can have a significant impact on performance
@(require_results)
MAX_AABB_MARGIN :: proc "c" () -> f32 {
	return 0.05 * GetLengthUnitsPerMeter()
}
