package box3d

// Foreign imports are file scoped in Odin, so this file repeats the block of box3d.odin.
when ODIN_OS == .Windows {
	foreign import lib {
		"lib/box3d_windows_amd64.lib",
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	foreign import lib {
		"lib/box3d_linux_amd64.a",
		"system:m",
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {
		"lib/box3d_linux_arm64.a",
		"system:m",
	}
} else when ODIN_OS == .Darwin && ODIN_ARCH == .arm64 {
	foreign import lib {
		"lib/box3d_darwin_arm64.a",
	}
} else when ODIN_OS == .Darwin && ODIN_ARCH == .amd64 {
	foreign import lib {
		"lib/box3d_darwin_amd64.a",
	}
} else {
	foreign import lib "system:box3d"
}

// Translated from include/box3d/types.h. Assumes BOX3D_DOUBLE_PRECISION is not defined (Pos is a Vec3).

DEFAULT_CATEGORY_BITS :: max(u64)
DEFAULT_MASK_BITS     :: max(u64)

// The task type for the pull model.
TaskType :: enum i32 {
	// Finding pairs of potentially colliding shapes. The broad-phase.
	taskPairs,

	// Computing contact manifolds. The narrow-phase.
	taskCollide,

	// Rebuilding the bounding volume hierarchy. A long running side task.
	taskTreeRebuild,

	// Splitting an island in order to let an island sleep.
	taskIslandSplit,

	// Solving constraints.
	taskSolver,

	// Updating body transforms and shape bounding boxes.
	taskFinalize,

	// Continuous collision detection.
	taskContinuous,

	// Sensor overlaps and events.
	taskSensors,

	// The type count.
	taskTypeCount,
}

// Task interface. This is the prototype for a Box3D task. Your task system is expected to run this
// callback on a worker thread, exactly once per enqueue, passing back the same taskContext pointer
// supplied to EnqueueTaskCallback.
TaskCallback :: #type proc "c" (taskContext: rawptr)

// These functions can be provided to Box3D to invoke a task system. Returns a pointer to the user's
// task object. May be nullptr. A nullptr indicates to Box3D that the work was executed serially
// within the callback and there is no need to call FinishTaskCallback. Otherwise the returned value
// must be non-null will be passed to FinishTaskCallback as the userTask.
// @param task the Box3D task to be called by the scheduler
// @param taskContext the Box3D context object that the scheduler must pass to the task
// @param userContext the scheduler context object that is opaque to Box3D
// @param taskType the task type that the scheduler can use for diagnostics
EnqueueTaskCallback :: #type proc "c" (task: TaskCallback, taskContext: rawptr, userContext: rawptr, taskType: TaskType) -> rawptr

// Finishes a user task object that wraps a Box3D task. This must block until the task has
// completed. The step blocks here on the tasks it spawned, so World_Step holds its stack across
// every fork/join. Drive it from a thread you can dedicate to the step, or from a fiber this
// callback can park to free the underlying thread. In a job system that cannot park a job's stack,
// do not call World_Step from inside a job: a job that blocks on its own sub-jobs without yielding
// its thread can deadlock. The in-tree scheduler instead runs other pending tasks on the waiting
// thread. This callback is optional. Without it World_Step waits on an internal semaphore that the
// last task of each phase signals, which suits task systems that can launch work but cannot wait on
// a single task.
FinishTaskCallback :: #type proc "c" (userTask: rawptr, userContext: rawptr)

// A task in the pull model.
Task :: struct {
	// The task function.
	fcn: TaskCallback,

	// The context that must be passed to the task function. (C name: context)
	taskContext: rawptr,

	// The task type. Informational.
	type: TaskType,

	// Is this task deferred? This indicates that this task must be joined at a later stage instead
	// of immediately before the next stage.
	// @see TaskBatch::joinTasks
	deferred: bool,
}

// A batch of tasks for the pull model.
TaskBatch :: struct {
	// The regular tasks that must be executed in this stage.
	tasks: [^]Task,

	// The task count.
	count: i32,

	// Earlier tasks that must now be joined before the next stage.
	joinTasks: [^]Task,

	// The join task count.
	joinCount: i32,
}

// Opaque in C (declared as a forward typedef, defined further below).

// The user needs to be able to create debug draw shapes for multi-pass rendering to work
// efficiently. These user shapes are created and destroyed via callback so they can be bound to
// shape lifetime and scaling updates.
CreateDebugShapeCallback :: #type proc "c" (debugShape: ^DebugShape, userContext: rawptr) -> rawptr
DestroyDebugShapeCallback :: #type proc "c" (userShape: rawptr, userContext: rawptr)

// Optional friction mixing callback. This intentionally provides no context objects because this
// is called from a worker thread.
// @warning This function should not attempt to modify Box3D state or user application state.
FrictionCallback :: #type proc "c" (frictionA: f32, userMaterialIdA: u64, frictionB: f32, userMaterialIdB: u64) -> f32

// Optional restitution mixing callback. This intentionally provides no context objects because
// this is called from a worker thread.
// @warning This function should not attempt to modify Box3D state or user application state.
RestitutionCallback :: #type proc "c" (restitutionA: f32, userMaterialIdA: u64, restitutionB: f32, userMaterialIdB: u64) -> f32

// Prototype for a contact filter callback. This is called when a contact pair is considered for
// collision. This allows you to perform custom logic to prevent collision between shapes. This is
// only called if one of the two shapes has custom filtering enabled. @see ShapeDef.
// Notes:
// - this function must be thread-safe
// - this is only called if one of the two shapes has enabled custom filtering
// - this is called only for awake dynamic bodies
// Return false if you want to disable the collision
// @warning Do not attempt to modify the world inside this callback
CustomFilterFcn :: #type proc "c" (shapeIdA: ShapeId, shapeIdB: ShapeId, ctx: rawptr) -> bool

// Prototype for a pre-solve callback. This is called after a contact is updated. This allows you
// to inspect a collision before it goes to the solver.
// Notes:
// - this function must be thread-safe
// - this is only called if the shape has enabled pre-solve events
// - this may be called for awake dynamic bodies and sensors
// - this is not called for sensors
// Return false if you want to disable the contact this step
// This has limited information because it is used during CCD which does not have the full contact
// manifold.
// @warning Do not attempt to modify the world inside this callback
PreSolveFcn :: #type proc "c" (shapeIdA: ShapeId, shapeIdB: ShapeId, point: Pos, normal: Vec3, ctx: rawptr) -> bool

// Prototype callback for overlap queries. Called for each shape found in the query.
// @see World_OverlapAABB
// @return false to terminate the query.
OverlapResultFcn :: #type proc "c" (shapeId: ShapeId, ctx: rawptr) -> bool

// Prototype callback for ray casts. Called for each shape found in the query. You control how the
// ray cast proceeds by returning a float:
// return -1: ignore this shape and continue
// return 0: terminate the ray cast
// return fraction: clip the ray to this point
// return 1: don't clip the ray and continue
// @param shapeId the shape hit by the ray
// @param point the point of initial intersection
// @param normal the normal vector at the point of intersection
// @param fraction the fraction along the ray at the point of intersection
// @param userMaterialId the shape or triangle surface type
// @param triangleIndex the triangle index for mesh or height field shapes or -1 for other shape types
// @param childIndex the child shape index for compound shapes
// @param ctx the user context
// @return -1 to filter, 0 to terminate, fraction to clip the ray for closest hit, 1 to continue
// @see World_CastRay
CastResultFcn :: #type proc "c" (shapeId: ShapeId, point: Pos, normal: Vec3, fraction: f32, userMaterialId: u64, triangleIndex: i32, childIndex: i32, ctx: rawptr) -> f32

// Optional world capacities that can be use to avoid run-time allocations. The biggest benefit of
// these it to avoid the associated memory copy costs for large worlds.
Capacity :: struct {
	// Number of expected static shapes.
	staticShapeCount: i32,

	// Number of expected dynamic and kinematic shapes.
	dynamicShapeCount: i32,

	// Number of expected static bodies.
	staticBodyCount: i32,

	// Number of expected dynamic and kinematic bodies.
	dynamicBodyCount: i32,

	// Number of expected contacts.
	contactCount: i32,
}

// World definition used to create a simulation world. Must be initialized using DefaultWorldDef.
WorldDef :: struct {
	// Gravity vector. Box3D has no up-vector defined.
	gravity: Vec3,

	// Restitution speed threshold, usually in m/s. Collisions above this speed have restitution
	// applied (will bounce).
	restitutionThreshold: f32,

	// Number of iterations of the restitution solver. More iterations can lead to less box spinning.
	// @see MAX_RESTITUTION_ITERATIONS
	restitutionIterations: i32,

	// Enable full contact propagation in the restitution solver. Expensive.
	enableRestitutionPropagation: bool,

	// Hit event speed threshold, usually in m/s. Collisions above this speed can generate hit
	// events if the shape also enables hit events.
	hitEventThreshold: f32,

	// Contact stiffness. Cycles per second. Increasing this increases the speed of overlap
	// recovery, but can introduce jitter.
	contactHertz: f32,

	// Contact bounciness. Non-dimensional. You can speed up overlap recovery by decreasing this
	// with the trade-off that overlap resolution becomes more energetic.
	contactDampingRatio: f32,

	// This parameter controls how fast overlap is resolved and usually has units of meters per
	// second. This only puts a cap on the resolution speed. The resolution speed is increased by
	// increasing the hertz and/or decreasing the damping ratio.
	contactSpeed: f32,

	// Maximum linear speed. Usually meters per second.
	maximumLinearSpeed: f32,

	// Use this to disable gyroscopic torque on sphere-like objects automatically. Range is [0, 1].
	// A sphere is 0 and a 1x1x2 box is 0.5.
	isotropicInertiaTolerance: f32,

	// Optional mixing callback for friction. The default uses sqrt(frictionA * frictionB).
	frictionCallback: FrictionCallback,

	// Optional mixing callback for restitution. The default uses max(restitutionA, restitutionB).
	restitutionCallback: RestitutionCallback,

	// Can bodies go to sleep to improve performance
	enableSleep: bool,

	// Enable continuous collision
	enableContinuous: bool,

	// Number of workers to use with the provided task system. Box3D performs best when using only
	// performance cores and accessing a single L2 cache. Efficiency cores and hyper-threading
	// provide little benefit and may even harm performance. This is clamped to the range
	// [1, MAX_WORKERS]. Using a value above 1 will turn on multithreading. If task callbacks are
	// provided then Box3D will use the user provided task system. Otherwise Box3D will create
	// threads and use an internal scheduler.
	workerCount: u32,

	// function to spawn task
	enqueueTask: EnqueueTaskCallback,

	// function to finish a task. Blocks and helps make progress.
	finishTask: FinishTaskCallback,

	// User context that is provided to enqueueTask and finishTask
	userTaskContext: rawptr,

	// User data associated with a world
	userData: rawptr,

	// Used to create debug draw shapes. This is called when a shape is first drawn using DebugDraw.
	createDebugShape: CreateDebugShapeCallback,

	// Used to destroy debug draw shapes. This is called when a shape is modified or destroyed.
	destroyDebugShape: DestroyDebugShapeCallback,

	// This is passed to the debug shape callbacks to provide a user context.
	userDebugShapeContext: rawptr,

	// Optional initial capacities
	capacity: Capacity,

	// Used internally to detect a valid definition. DO NOT SET.
	internalValue: i32,
}

// The body simulation type. Each body is one of these three types. The type determines how the
// body behaves in the simulation.
BodyType :: enum i32 {
	// zero mass, zero velocity, may be manually moved
	staticBody = 0,

	// zero mass, velocity set by user, moved by solver
	kinematicBody = 1,

	// positive mass, velocity determined by forces, moved by solver
	dynamicBody = 2,

	// number of body types
	bodyTypeCount,
}

// A body definition holds all the data needed to construct a rigid body. You can safely re-use
// body definitions. Shapes are added to a body after construction. Body definitions are temporary
// objects used to bundle creation parameters. Must be initialized using DefaultBodyDef().
BodyDef :: struct {
	// The body type: static, kinematic, or dynamic.
	type: BodyType,

	// The initial world position of the body. Bodies should be created with the desired position.
	// @note Creating bodies at the origin and then moving them nearly doubles the cost of body
	// creation, especially if the body is moved after shapes have been added.
	position: Pos,

	// The initial world rotation of the body.
	rotation: Quat,

	// The initial linear velocity of the body's origin. Usually in meters per second.
	linearVelocity: Vec3,

	// The initial angular velocity of the body. Radians per second.
	angularVelocity: Vec3,

	// Linear damping is used to reduce the linear velocity. The damping parameter can be larger
	// than 1 but the damping effect becomes sensitive to the time step when the damping parameter
	// is large. Generally linear damping is undesirable because it makes objects move slowly as if
	// they are floating.
	linearDamping: f32,

	// Angular damping is used to reduce the angular velocity. The damping parameter can be larger
	// than 1.0f but the damping effect becomes sensitive to the time step when the damping
	// parameter is large. Angular damping can be used to slow down rotating bodies.
	angularDamping: f32,

	// Scale the gravity applied to this body. Non-dimensional.
	gravityScale: f32,

	// Sleep speed threshold, default is 0.05 meters per second
	sleepThreshold: f32,

	// Continuous collision safety factor. The solver only uses continuous collision if there is a
	// risk of tunneling. If the body is moving fast enough to risk tunneling then it is considered
	// a "fast body". This improves performance and prevents movement hitches. If a body moving N
	// meter risks tunneling, then the body will be considered fast if it moves more than a
	// safetyFactor times N meters over one full time step. Non-dimensional. Recommended range
	// [0.01, 0.5]. Default is 0.5 for high performance with low tunneling risk.
	safetyFactor: f32,

	// Optional body name for debugging.
	name: cstring,

	// Use this to store application specific body data.
	userData: rawptr,

	// Fully lock the rotation of this body by setting the inverse inertia tensor to zero. This also
	// keeps the angular velocity at zero.
	fixedRotation: bool,

	// Set this flag to false if this body should never fall asleep.
	enableSleep: bool,

	// Is this body initially awake or sleeping?
	isAwake: bool,

	// Treat this body as a high speed object that performs continuous collision detection against
	// dynamic and kinematic bodies, but not other bullet bodies.
	// @warning Bullets should be used sparingly. They are not a solution for general
	// dynamic-versus-dynamic continuous collision. They do not guarantee accurate collision if both
	// bodies are fast moving because the bullet does a continuous check after all non-bullet bodies
	// have moved. You could get unlucky and have the bullet body end a time step very close to a
	// non-bullet body and the non-bullet body then moves over the bullet body. In continuous
	// collision, initial overlap is ignored to avoid freezing bodies in place. I do not recommend
	// using them for game projectiles if precise collision timing is needed. Instead consider using
	// a ray or shape cast. You can use a marching ray or shape cast for projectile that moves over
	// time. If you want a fast moving projectile to collide with a fast moving target, you need to
	// consider the relative movement in your ray or shape cast. This is out of the scope of Box3D.
	// So what are good use cases for bullets? Pinball games or games with dynamic containers that
	// hold other objects. It should be a use case where it doesn't break the game if there is a
	// collision missed, but having them captured improves the quality of the game.
	isBullet: bool,

	// Used to disable a body. A disabled body does not move or collide.
	isEnabled: bool,

	// This allows this body to bypass rotational speed limits. Should only be used for circular
	// objects, like wheels.
	allowFastRotation: bool,

	// Enable contact recycling. True by default. Leaving this enabled improves performance but may
	// lead to ghost collision that should be avoided on characters.
	enableContactRecycling: bool,

	// Used internally to detect a valid definition. DO NOT SET.
	internalValue: i32,
}

// This is used to filter collision on shapes. It affects shape-vs-shape collision and
// shape-versus-query collision (such as World_CastRay).
Filter :: struct {
	// The collision category bits. Normally you would just set one bit. The category bits should
	// represent your application object types. For example:
	//   Static  = 0x00000001,
	//   Dynamic = 0x00000002,
	//   Debris  = 0x00000004,
	//   Player  = 0x00000008,
	categoryBits: u64,

	// The collision mask bits. This states the categories that this shape would accept for
	// collision. For example, you may want your player to only collide with static objects and
	// other players: maskBits = Static | Player
	maskBits: u64,

	// Collision groups allow a certain group of objects to never collide (negative) or always
	// collide (positive). A group index of zero has no effect. Non-zero group filtering always wins
	// against the mask bits. For example, you may want ragdolls to collide with other ragdolls but
	// you don't want ragdoll self-collision. In this case you would give each ragdoll a unique
	// negative group index and apply that group index to all shapes on the ragdoll.
	groupIndex: i32,
}

// Material properties supported per triangle on meshes and height fields
SurfaceMaterial :: struct {
	// The Coulomb (dry) friction coefficient, usually in the range [0,1].
	friction: f32,

	// The coefficient of restitution (bounce) usually in the range [0,1].
	// https://en.wikipedia.org/wiki/Coefficient_of_restitution
	restitution: f32,

	// The rolling resistance usually in the range [0,1]. This is only used for spheres and capsules.
	rollingResistance: f32,

	// The tangent velocity for conveyor belts. This is local to the shape and will be projected
	// onto the contact surface.
	tangentVelocity: Vec3,

	// User material identifier. This is passed with query results and to friction and restitution
	// combining functions. It is not used internally.
	userMaterialId: u64,

	// Custom debug draw color. Ignored if 0. The low 24 bits are RGB. The high byte may carry a
	// DebugMaterial preset, see MakeDebugColor.
	// @see HexColor
	customColor: u32,

	// Explicit padding. Must be zero.
	padding: u32,
}

// Shape type
ShapeType :: enum i32 {
	// A capsule is an extruded sphere
	capsuleShape,

	// A baked compound shape composed of spheres, capsules, hulls, and meshes
	compoundShape,

	// A height field useful for terrain
	heightShape,

	// A convex hull
	hullShape,

	// A triangle soup
	meshShape,

	// A sphere with an offset
	sphereShape,

	// The number of shape types
	shapeTypeCount,
}

// Used to create a shape
ShapeDef :: struct {
	// Optional shape name for debugging
	name: cstring,

	// Use this to store application specific shape data.
	userData: rawptr,

	// Surface material used on mesh shapes per triangle. Ignored for convex shapes. Ignored for
	// compound shapes.
	materials: [^]SurfaceMaterial,

	// Surface material count.
	materialCount: i32,

	// The base surface material. Ignored for compound shapes.
	baseMaterial: SurfaceMaterial,

	// The density, usually in kg/m^3.
	density: f32,

	// Explosion scale for World_Explode. non-dimensional
	explosionScale: f32,

	// Contact filtering data.
	filter: Filter,

	// Enable custom filtering. Only one of the two shapes needs to enable custom filtering. See
	// WorldDef.
	enableCustomFiltering: bool,

	// A sensor shape generates overlap events but never generates a collision response. Sensors do
	// not have continuous collision. Instead, use a ray or shape cast for those scenarios. Sensors
	// still contribute to the body mass if they have non-zero density.
	// @note Sensor events are disabled by default.
	// @see enableSensorEvents
	isSensor: bool,

	// Enable sensor events for this shape. This applies to sensors and non-sensors. False by
	// default, even for sensors. Only convex shapes may act as sensor visitors.
	enableSensorEvents: bool,

	// Enable contact events for this shape. Only applies to kinematic and dynamic bodies. Ignored
	// for sensors. False by default.
	enableContactEvents: bool,

	// Enable hit events for this shape. Only applies to kinematic and dynamic bodies. Ignored for
	// sensors. False by default.
	enableHitEvents: bool,

	// Enable pre-solve contact events for this shape. Only applies to dynamic bodies. These are
	// expensive and must be carefully handled due to multithreading. Ignored for sensors.
	enablePreSolveEvents: bool,

	// When shapes are created they will scan the environment for collision the next time step. This
	// can significantly slow down static body creation when there are many static shapes. This is
	// flag is ignored for dynamic and kinematic shapes which always invoke contact creation.
	invokeContactCreation: bool,

	// Should the body update the mass properties when this shape is created. Default is true.
	// Warning: if this is false, you MUST call Body_ApplyMassFromShapes or Body_SetMassData before
	// simulating the world.
	updateBodyMass: bool,

	// Enable speculative collision. Leave this true unless you care about reducing ghost collision
	// more than continuous collision under rotation.
	// Experimental: this can only disable speculative contact between hulls and triangles (meshes
	// and height fields).
	enableSpeculativeContact: bool,

	// Used internally to detect a valid definition. DO NOT SET.
	internalValue: i32,
}

// Profiling data. Times are in milliseconds.
Profile :: struct {
	step:                f32,
	pairs:               f32,
	collide:             f32,
	solve:               f32,
	solverSetup:         f32,
	constraints:         f32,
	prepareConstraints:  f32,
	integrateVelocities: f32,
	warmStart:           f32,
	solveImpulses:       f32,
	integratePositions:  f32,
	relaxImpulses:       f32,
	restitution:         f32,
	storeImpulses:       f32,
	splitIslands:        f32,
	transforms:          f32,
	sensorHits:          f32,
	jointEvents:         f32,
	hitEvents:           f32,
	refit:               f32,
	bullets:             f32,
	sleepIslands:        f32,
	sensors:             f32,
}

// Counters that give details of the simulation size.
Counters :: struct {
	byteCount:         i64,
	bodyCount:         i32,
	shapeCount:        i32,
	contactCount:      i32,
	jointCount:        i32,
	islandCount:       i32,
	stackUsed:         i32,
	arenaCapacity:     i32,
	staticTreeHeight:  i32,
	treeHeight:        i32,
	satCallCount:      i32,
	satCacheHitCount:  i32,
	taskCount:         i32,
	enqueueCount:      i32,
	colorCounts:       [24]i32,
	manifoldCounts:    [MAX_MANIFOLDS]i32,

	// Number of contacts touched by the collide pass: graph contacts + awake-set non-touching
	awakeContactCount: i32,

	// Number of contacts recycled in the most recent step.
	recycledContactCount: i32,

	// Maximum number of time of impact outer iterations
	distanceIterations: i32,

	// Maximum TOI push backs.
	pushBackIterations: i32,

	// Maximum TOI root solver iterations.
	rootIterations: i32,
}

// Joint type enumeration. This is useful because all joint types use JointId and sometimes you
// want to get the type of a joint.
JointType :: enum i32 {
	parallelJoint,
	distanceJoint,
	filterJoint,
	motorJoint,
	prismaticJoint,
	revoluteJoint,
	sphericalJoint,
	weldJoint,
	wheelJoint,
	moverJoint,
	pogoJoint,
	motionLockJoint,
	tireJoint,
}

// Base joint definition used by all joint types. The local frames are measured from the body's
// origin rather than the center of mass because:
// 1. You might not know where the center of mass will be.
// 2. If you add/remove shapes from a body and recompute the mass, the joints will be broken.
JointDef :: struct {
	// User data pointer
	userData: rawptr,

	// The first attached body
	bodyIdA: BodyId,

	// The second attached body
	bodyIdB: BodyId,

	// The first local joint frame
	localFrameA: Transform,

	// The second local joint frame
	localFrameB: Transform,

	// Force threshold for joint events
	forceThreshold: f32,

	// Torque threshold for joint events
	torqueThreshold: f32,

	// Constraint hertz (advanced feature)
	constraintHertz: f32,

	// Constraint damping ratio (advanced feature)
	constraintDampingRatio: f32,

	// Debug draw scale
	drawScale: f32,

	// Set this flag to true if the attached bodies should collide
	collideConnected: bool,

	// Used internally to detect a valid definition. DO NOT SET.
	internalValue: i32,
}

// Distance joint definition. Connects a point on body A with a point on body B by a segment.
// Useful for ropes and springs.
DistanceJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// The rest length of this joint. Clamped to a stable minimum value.
	length: f32,

	// Enable the distance constraint to behave like a spring. If false then the distance joint will
	// be rigid, overriding the limit and motor.
	enableSpring: bool,

	// The lower spring force controls how much tension it can sustain
	lowerSpringForce: f32,

	// The upper spring force controls how much compression it can sustain
	upperSpringForce: f32,

	// The spring linear stiffness Hertz, cycles per second
	hertz: f32,

	// The spring linear damping ratio, non-dimensional
	dampingRatio: f32,

	// Enable/disable the joint limit
	enableLimit: bool,

	// Minimum length. Clamped to a stable minimum value.
	minLength: f32,

	// Maximum length. Must be greater than or equal to the minimum length.
	maxLength: f32,

	// Enable/disable the joint motor
	enableMotor: bool,

	// The maximum motor force, usually in newtons
	maxMotorForce: f32,

	// The desired motor speed, usually in meters per second
	motorSpeed: f32,
}

// A motor joint is used to control the relative position and velocity between two bodies.
MotorJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// The desired linear velocity
	linearVelocity: Vec3,

	// The maximum motor force in newtons
	maxVelocityForce: f32,

	// The desired angular velocity
	angularVelocity: Vec3,

	// The maximum motor torque in newton-meters
	maxVelocityTorque: f32,

	// Linear spring hertz for position control
	linearHertz: f32,

	// Linear spring damping ratio
	linearDampingRatio: f32,

	// Maximum spring force in newtons
	maxSpringForce: f32,

	// Angular spring hertz for position control
	angularHertz: f32,

	// Angular spring damping ratio
	angularDampingRatio: f32,

	// Maximum spring torque in newton-meters
	maxSpringTorque: f32,
}

// A mover joint is used to move a dynamic character mover through velocity commands. Force is only
// applied in the xz plane of joint frame B. Does not affect rotation.
MoverJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// The desired linear velocity
	linearVelocity: Vec3,

	// The maximum motor force in newtons.
	maxForce: f32,
}

// The pogo joint is used for the dynamic character mover. The pogo axis is along the frame B
// y-axis.
PogoJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// Normal vector at the contact
	normal: Vec3,

	// The spring stiffness Hertz, cycles per second
	hertz: f32,

	// The spring damping ratio, non-dimensional
	dampingRatio: f32,

	// Spring length.
	restLength: f32,

	// Maximum tension force. Controls how sticky the mover is to ground.
	maxTensionForce: f32,

	// Maximum compression force. How hard the pogo pushes the mover up from the ground.
	maxCompressionForce: f32,

	// The initial pogo internal impulse. The pogo is typically recreated every frame. This gives a
	// way to move the internal state forward for smoother spring behavior.
	impulse: f32,

	// The initial pogo internal velocity. The pogo is typically recreated every frame. This gives a
	// way to move the internal state forward for smoother spring behavior.
	velocity: f32,
}

// A filter joint is used to disable collision between two specific bodies.
FilterJointDef :: struct {
	// Base joint definition
	base: JointDef,
}

// Parallel joint definition. Constrains the angle between axis z in body A and axis z in body B
// using a spring. Useful to keep a body upright.
ParallelJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// The spring stiffness Hertz, cycles per second
	hertz: f32,

	// The spring damping ratio, non-dimensional
	dampingRatio: f32,

	// The maximum spring torque, typically in newton-meters.
	maxTorque: f32,
}

// A motion lock joint is designed to restriction motion to a point, line, plane. It can also be
// used to simulate 2D planar motion. All restrictions are relative to the joint frame in body A.
MotionLockJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// Lock movement along the x axis.
	lockLinearX: bool,

	// Lock movement along the y axis.
	lockLinearY: bool,

	// Lock movement along the z axis.
	lockLinearZ: bool,

	// Only allow rotation about the frame A z-axis.
	lockAngularXY: bool,
}

// Prismatic joint definition. Body B may slide along the x-axis in local frame A. Body B cannot
// rotate relative to body A. The joint translation is zero when the local frame origins coincide in
// world space.
PrismaticJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// Enable a linear spring along the prismatic joint axis
	enableSpring: bool,

	// The spring stiffness Hertz, cycles per second
	hertz: f32,

	// The spring damping ratio, non-dimensional
	dampingRatio: f32,

	// The target translation for the joint in meters. The spring-damper will drive to this
	// translation.
	targetTranslation: f32,

	// Enable/disable the joint limit
	enableLimit: bool,

	// The lower translation limit
	lowerTranslation: f32,

	// The upper translation limit
	upperTranslation: f32,

	// Enable/disable the joint motor
	enableMotor: bool,

	// The maximum motor force, typically in newtons
	maxMotorForce: f32,

	// The desired motor speed, typically in meters per second
	motorSpeed: f32,
}

// Revolute joint definition. A point on body B is fixed to a point on body A. Allows relative
// rotation about the z-axis.
RevoluteJointDef :: struct {
	// Base joint definition.
	base: JointDef,

	// The bodyB angle minus bodyA angle in the reference state (radians). This defines the zero
	// angle for the joint limit.
	targetAngle: f32,

	// Enable a rotational spring on the revolute hinge axis.
	enableSpring: bool,

	// The spring stiffness Hertz, cycles per second.
	hertz: f32,

	// The spring damping ratio, non-dimensional.
	dampingRatio: f32,

	// The maximum spring torque. Usually in newton-meters.
	maxSpringTorque: f32,

	// A flag to enable joint limits.
	enableLimit: bool,

	// The lower angle for the joint limit in radians. Minimum of -0.99*pi radians.
	lowerAngle: f32,

	// The upper angle for the joint limit in radians. Maximum of 0.99*pi radians.
	upperAngle: f32,

	// A flag to enable the joint motor.
	enableMotor: bool,

	// The maximum motor torque, typically in newton-meters.
	maxMotorTorque: f32,

	// The desired motor speed in radians per second.
	motorSpeed: f32,
}

// Spherical joint definition. A point on body B is fixed to a point on body A. Allows rotation
// about the shared point.
SphericalJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// Enable a rotational spring that attempts to align the two joint frames. Avoid creating a
	// conflict between the spring and the limits. A conflict can lead to undesirable rotation.
	enableSpring: bool,

	// The spring stiffness Hertz, cycles per second. This may be clamped internally according to
	// the time step to maintain stability. Non-negative number.
	hertz: f32,

	// The spring damping ratio, non-dimensional. Non-negative number.
	dampingRatio: f32,

	// Target spring rotation, joint frame B relative to joint frame A.
	targetRotation: Quat,

	// A flag to enable the cone limit. The cone is centered on the frameA z-axis.
	enableConeLimit: bool,

	// The angle for the cone limit in radians. Valid range is [0, pi]
	coneAngle: f32,

	// A flag to enable the twist limit. The twist is centered on the frameB z-axis.
	enableTwistLimit: bool,

	// The angle for the lower twist limit in radians. Minimum of -0.99*pi radians.
	lowerTwistAngle: f32,

	// The angle for the upper twist limit in radians. Maximum of 0.99*pi radians.
	upperTwistAngle: f32,

	// A flag to enable the joint motor
	enableMotor: bool,

	// The maximum motor torque, typically in newton-meters. Non-negative number.
	maxMotorTorque: f32,

	// The desired motor angular velocity in joint frame A in radians per second.
	motorVelocity: Vec3,
}

// Tire joint definition. The axle is along the local z-axis in body B.
TireJointDef :: struct {
	// Base joint definition.
	base: JointDef,

	// The contact normal.
	normal: Vec3,

	// The wheel radius.
	radius: f32,

	// The wheel half width.
	halfWidth: f32,

	// The maximum suspension length.
	maxSuspensionLength: f32,

	// The rest length can be longer than the suspension length to preload the spring.
	restLength: f32,

	// The supension stiffness in Hertz.
	suspensionHertz: f32,

	// The suspension damping ratio during extension. 1 for critical damping.
	suspensionDampingRatio: f32,

	// The suspension damping ratio under compression.
	bumpDampingRatio: f32,

	// Used to clamp the suspension force.
	maxSuspensionForce: f32,

	// The bottom-out stiffness.
	bumpStopHertz: f32,

	// The bottom-out damping ratio.
	bumpStopDampingRatio: f32,

	// The lateral friction coeffiction.
	lateralFriction: f32,

	// The longitudinal friction coefficient.
	rollingFriction: f32,

	// The tire rolling resistance.
	rollingResistance: f32,

	// The current brake force.
	brakeForce: f32,

	// Used to offset the friction force vertically to reduce the chance of roll-over.
	tireForceHeight: f32,

	// The suspension impulse brought forward from the previous tire joint.
	suspensionImpulse: f32,

	// The bottom-out impulse brought forward from the previous tire joint.
	stopImpulse: f32,

	// The lateral friction impulse brought forward from the previous tire joint.
	lateralImpulse: f32,

	// The longitudinal friction impulse brought forward from the previous tire joint.
	rollingImpulse: f32,
}

// Weld joint definition. Connects two bodies together rigidly. This constraint provides springs to
// mimic soft-body simulation.
// @note The approximate solver in Box3D cannot hold many bodies together rigidly
WeldJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// Linear stiffness expressed as Hertz (cycles per second). Use zero for maximum stiffness.
	linearHertz: f32,

	// Angular stiffness as Hertz (cycles per second). Use zero for maximum stiffness.
	angularHertz: f32,

	// Linear damping ratio, non-dimensional. Use 1 for critical damping.
	linearDampingRatio: f32,

	// Linear damping ratio, non-dimensional. Use 1 for critical damping.
	angularDampingRatio: f32,
}

// Wheel joint definition. Body A is the chassis and body B is the wheel. The wheel rotates around
// the local z-axis in frame B. The wheel translates along the local x-axis in frame A. The wheel
// can optionally steer along the x-axis in frame A.
WheelJointDef :: struct {
	// Base joint definition
	base: JointDef,

	// Enable a linear spring along the local axis
	enableSuspensionSpring: bool,

	// Spring stiffness in Hertz
	suspensionHertz: f32,

	// Spring damping ratio, non-dimensional
	suspensionDampingRatio: f32,

	// Enable/disable the joint linear limit
	enableSuspensionLimit: bool,

	// The lower suspension translation limit
	lowerSuspensionLimit: f32,

	// The upper translation limit
	upperSuspensionLimit: f32,

	// Enable/disable the joint rotational motor
	enableSpinMotor: bool,

	// The maximum motor torque, typically in newton-meters
	maxSpinTorque: f32,

	// The desired motor speed in radians per second
	spinSpeed: f32,

	// Enable steering, otherwise the steering is fixed forward
	enableSteering: bool,

	// Steering stiffness in Hertz
	steeringHertz: f32,

	// Spring damping ratio, non-dimensional
	steeringDampingRatio: f32,

	// The target steering angle in radians
	targetSteeringAngle: f32,

	// The maximum steering torque in N*m
	maxSteeringTorque: f32,

	// Enable/disable the steering angular limit
	enableSteeringLimit: bool,

	// The lower steering angle in radians
	lowerSteeringLimit: f32,

	// The upper steering angle in radians
	upperSteeringLimit: f32,
}

// The explosion definition is used to configure options for explosions. Explosions consider shape
// geometry when computing the impulse.
ExplosionDef :: struct {
	// Mask bits to filter shapes
	maskBits: u64,

	// The center of the explosion in world space
	position: Pos,

	// The radius of the explosion
	radius: f32,

	// The falloff distance beyond the radius. Impulse is reduced to zero at this distance.
	falloff: f32,

	// Impulse per unit area. This applies an impulse according to the shape area that is facing the
	// explosion. Explosions only apply to spheres, capsules, and hulls. This may be negative for
	// implosions.
	impulsePerArea: f32,
}

// A begin-touch event is generated when a shape starts to overlap a sensor shape.
SensorBeginTouchEvent :: struct {
	// The id of the sensor shape
	sensorShapeId: ShapeId,

	// The id of the shape that began touching the sensor shape
	visitorShapeId: ShapeId,
}

// An end touch event is generated when a shape stops overlapping a sensor shape. These include
// things like setting the transform, destroying a body or shape, or changing a filter. You will
// also get an end event if the sensor or visitor are destroyed. Therefore you should always confirm
// the shape id is valid using Shape_IsValid.
SensorEndTouchEvent :: struct {
	// The id of the sensor shape
	// @warning this shape may have been destroyed
	// @see Shape_IsValid
	sensorShapeId: ShapeId,

	// The id of the shape that stopped touching the sensor shape
	// @warning this shape may have been destroyed
	// @see Shape_IsValid
	visitorShapeId: ShapeId,
}

// Sensor events are buffered in the world and are available as begin/end overlap event arrays
// after the time step is complete.
// Note: these may become invalid if bodies and/or shapes are destroyed
SensorEvents :: struct {
	// Array of sensor begin touch events
	beginEvents: [^]SensorBeginTouchEvent,

	// Array of sensor end touch events
	endEvents: [^]SensorEndTouchEvent,

	// The number of begin touch events
	beginCount: i32,

	// The number of end touch events
	endCount: i32,
}

// A begin-touch event is generated when two shapes begin touching.
ContactBeginTouchEvent :: struct {
	// Id of the first shape
	shapeIdA: ShapeId,

	// Id of the second shape
	shapeIdB: ShapeId,

	// The transient contact id. This contact may be destroyed automatically when the world is
	// modified or simulated. Use Contact_IsValid before using this id.
	contactId: ContactId,
}

// An end touch event is generated when two shapes stop touching. You will get an end event if you
// do anything that destroys contacts previous to the last world step. These include things like
// setting the transform, destroying a body or shape, or changing a filter or body type.
ContactEndTouchEvent :: struct {
	// Id of the first shape
	// @warning this shape may have been destroyed
	// @see Shape_IsValid
	shapeIdA: ShapeId,

	// Id of the second shape
	// @warning this shape may have been destroyed
	// @see Shape_IsValid
	shapeIdB: ShapeId,

	// Id of the contact.
	// @warning this contact may have been destroyed
	// @see Contact_IsValid
	contactId: ContactId,
}

// A hit touch event is generated when two shapes collide with a speed faster than the hit speed
// threshold. This may be reported for speculative contacts that have a confirmed impulse.
ContactHitEvent :: struct {
	// Id of the first shape
	shapeIdA: ShapeId,

	// Id of the second shape
	shapeIdB: ShapeId,

	// Id of the contact.
	// @warning this contact may have been destroyed
	// @see Contact_IsValid
	contactId: ContactId,

	// Point where the shapes hit at the beginning of the time step. This is a mid-point between the
	// two surfaces. It could be at speculative point where the two shapes were not touching at the
	// beginning of the time step.
	point: Pos,

	// Normal vector pointing from shape A to shape B
	normal: Vec3,

	// The speed the shapes are approaching. Always positive. Typically in meters per second.
	approachSpeed: f32,

	// Linear velocity of body A's center of mass at the beginning of the time step, before the
	// solver resolved the hit. Zero for a static body.
	linearVelocityA: Vec3,

	// Angular velocity of body A at the beginning of the time step. Zero for a static body.
	angularVelocityA: Vec3,

	// Linear velocity of body B's center of mass at the beginning of the time step, before the
	// solver resolved the hit. Zero for a static body.
	linearVelocityB: Vec3,

	// Angular velocity of body B at the beginning of the time step. Zero for a static body.
	angularVelocityB: Vec3,

	// User material on shape A
	userMaterialIdA: u64,

	// User material on shape B
	userMaterialIdB: u64,
}

// Contact events are buffered in the world and are available as event arrays after the time step
// is complete.
// Note: these may become invalid if bodies and/or shapes are destroyed
ContactEvents :: struct {
	// Array of begin touch events
	beginEvents: [^]ContactBeginTouchEvent,

	// Array of end touch events
	endEvents: [^]ContactEndTouchEvent,

	// Array of hit events
	hitEvents: [^]ContactHitEvent,

	// Number of begin touch events
	beginCount: i32,

	// Number of end touch events
	endCount: i32,

	// Number of hit events
	hitCount: i32,
}

// Body move events triggered when a body moves. Triggered when a body moves due to simulation. Not
// reported for bodies moved by the user. This also has a flag to indicate that the body went to
// sleep so the application can also sleep that actor/entity/object associated with the body. On the
// other hand if the flag does not indicate the body went to sleep then the application can treat
// the actor/entity/object associated with the body as awake. This is an efficient way for an
// application to update game object transforms rather than calling functions such as
// Body_GetTransform() because this data is delivered as a contiguous array and it is only
// populated with bodies that have moved.
// @note If sleeping is disabled all dynamic and kinematic bodies will trigger move events.
BodyMoveEvent :: struct {
	// The body user data.
	userData: rawptr,

	// The body transform.
	transform: WorldTransform,

	// The body id.
	bodyId: BodyId,

	// Did the body fall asleep this time step?
	fellAsleep: bool,
}

// Body events are buffered in the world and are available as event arrays after the time step is
// complete.
// Note: this data becomes invalid if bodies are destroyed
BodyEvents :: struct {
	// Array of move events
	moveEvents: [^]BodyMoveEvent,

	// Number of move events
	moveCount: i32,
}

// Joint events report joints that are awake and have a force and/or torque exceeding the
// threshold. The observed forces and torques are not returned for efficiency reasons.
JointEvent :: struct {
	// The joint id
	jointId: JointId,

	// The user data from the joint for convenience
	userData: rawptr,
}

// Joint events are buffered in the world and are available as event arrays after the time step is
// complete.
// Note: this data becomes invalid if joints are destroyed
JointEvents :: struct {
	// Array of events
	jointEvents: [^]JointEvent,

	// Number of events
	count: i32,
}

// The contact data for two shapes. By convention the manifold normal points from shape A to
// shape B.
// @see Shape_GetContactData() and Body_GetContactData()
ContactData :: struct {
	// The contact id. You may hold onto this to track a contact across time steps. This id may
	// become orphaned. Use Contact_IsValid before using it for other functions.
	contactId: ContactId,

	// The first shape id.
	shapeIdA: ShapeId,

	// The second shape id.
	shapeIdB: ShapeId,

	// The contact manifold. This points to internal data and may become invalid. Do not store this
	// pointer.
	manifolds: [^]Manifold,

	// The number of contact manifolds. For mesh and height-field collision there can be multiple
	// manifolds.
	manifoldCount: i32,
}

// The query filter is used to filter collisions between queries and shapes. For example, you may
// want a ray-cast representing a projectile to hit players and the static environment but not
// debris.
QueryFilter :: struct {
	// The collision category bits of this query. Normally you would just set one bit.
	categoryBits: u64,

	// The collision mask bits. This states the shape categories that this query would accept for
	// collision.
	maskBits: u64,

	// Optional id combined with name to identify this query in a recording, e.g. an entity id. Need
	// not be unique on its own. 0 with a null name means untagged. Ignored when not recording.
	id: u64,

	// Optional label combined with id to identify this query, e.g. "bullet". Need not be unique on
	// its own. The recorder hashes (id, name) into one stable key the viewer tracks the query by,
	// so the same id and name pair identifies the same query across frames. NULL means none.
	// Ignored when not recording.
	name: cstring,
}

// Low level ray cast input data.
RayCastInput :: struct {
	// Start point of the ray cast.
	origin: Vec3,

	// Translation of the ray cast. end = start + translation.
	translation: Vec3,

	// The maximum fraction of the translation to consider, typically 1
	maxFraction: f32,
}

// Result from World_RayCastClosest.
RayResult :: struct {
	// The shape hit.
	shapeId: ShapeId,

	// The world point of the hit.
	point: Pos,

	// The world normal of the shape surface at the hit point.
	normal: Vec3,

	// The user material id at the hit point. This can be per triangle if the shape is a mesh,
	// height-field, or compound with child mesh.
	userMaterialId: u64,

	// The fraction of the input ray.
	fraction: f32,

	// The triangle index if the shape is a mesh, height-field, or compound with child mesh.
	triangleIndex: i32,

	// The child index if the shape is a compound.
	childIndex: i32,

	// The number of BVH nodes visited. Diagnostic.
	nodeVisits: i32,

	// The number of BVH leaves visited. Diagnostic.
	leafVisits: i32,

	// Did the ray hit? If false, all other data is invalid.
	hit: bool,
}

// A shape proxy is used by the GJK algorithm. It can represent a convex shape.
ShapeProxy :: struct {
	// The point cloud.
	points: [^]Vec3,

	// The number of points. Do not exceed MAX_SHAPE_CAST_POINTS.
	count: i32,

	// The external radius of the point cloud.
	radius: f32,
}

// Low level shape cast input in generic form. This allows casting an arbitrary point cloud wrap
// with a radius. For example, a sphere is a single point with a non-zero radius. A capsule is two
// points with a non-zero radius. A box is four points with a zero radius.
ShapeCastInput :: struct {
	// A generic query shape.
	proxy: ShapeProxy,

	// The translation of the shape cast.
	translation: Vec3,

	// The maximum fraction of the translation to consider, typically 1.
	maxFraction: f32,

	// Allow shape cast to encroach when initially touching. This only works if the radius is
	// greater than zero.
	canEncroach: bool,
}

// Input for sweeping an AABB through a dynamic tree. The box is in the tree's world float frame.
// The caller folds the cast shape radius and any world origin into the box, so the tree traversal
// stays a conservative box sweep and the precise narrow phase happens per shape in the callback.
BoxCastInput :: struct {
	// The AABB to cast, in the tree's frame.
	box: AABB,

	// The sweep translation.
	translation: Vec3,

	// The maximum fraction of the translation to consider, typically 1.
	maxFraction: f32,
}

// Low level ray cast or shape-cast output data.
CastOutput :: struct {
	// The surface normal at the hit point.
	normal: Vec3,

	// The surface hit point.
	point: Vec3,

	// The fraction of the input translation at collision.
	fraction: f32,

	// The number of iterations used.
	iterations: i32,

	// The index of the mesh or height field triangle hit.
	triangleIndex: i32,

	// The index of the compound child shape.
	childIndex: i32,

	// The material index. May be -1 for null.
	materialIndex: i32,

	// Did the cast hit?
	hit: bool,
}

// Same type in single precision (BOX3D_DOUBLE_PRECISION is not supported by this binding).
WorldCastOutput :: CastOutput

// Body cast result for ray and shape casts.
BodyCastResult :: struct {
	// The shape hit.
	shapeId: ShapeId,

	// The world point on the shape surface.
	point: Pos,

	// The world normal vector on the shape surface.
	normal: Vec3,

	// The fraction along the ray hit. hit point = origin + fraction * translation
	fraction: f32,

	// The triangle index if the shape is a mesh or height-field.
	triangleIndex: i32,

	// The user material id at the hit point. This can be per triangle if the shape is a mesh,
	// height-field, or compound with child mesh.
	userMaterialId: u64,

	// The number of iterations used. Diagnostic.
	iterations: i32,

	// Did the cast hit? If false, all other fields are invalid.
	hit: bool,
}

// Used to warm start the GJK simplex. If you call this function multiple times with nearby
// transforms this might improve performance. Otherwise you can zero initialize this. The distance
// cache must be initialized to zero on the first call. Users should generally just zero
// initialize this structure for each call.
SimplexCache :: struct {
	// Value use to compare length, area, volume of two simplexes.
	metric: f32,

	// The number of stored simplex points
	count: u16,

	// The cached simplex indices on shape A
	indexA: [4]u8,

	// The cached simplex indices on shape B
	indexB: [4]u8,
}

emptyDistanceCache :: SimplexCache{}

// Input parameters for ShapeCast
ShapeCastPairInput :: struct {
	proxyA:       ShapeProxy, // The proxy for shape A
	proxyB:       ShapeProxy, // The proxy for shape B
	transform:    Transform,  // Transform of shape B in shape A's frame, the relative pose B in A
	translationB: Vec3,       // The translation of shape B, in A's frame
	maxFraction:  f32,        // The fraction of the translation to consider, typically 1
	canEncroach:  bool,       // Allows shapes with a radius to move slightly closer if already touching
}

// Input for ShapeDistance
DistanceInput :: struct {
	// The proxy for shape A
	proxyA: ShapeProxy,

	// The proxy for shape B
	proxyB: ShapeProxy,

	// Transform of shape B in shape A's frame, the relative pose B in A
	// (InvMulWorldTransforms( worldA, worldB )). The query is origin independent and runs in
	// frame A.
	transform: Transform,

	// Should the proxy radius be considered?
	useRadii: bool,
}

// Output for ShapeDistance
DistanceOutput :: struct {
	pointA:       Vec3, // Closest point on shapeA, in shape A's frame
	pointB:       Vec3, // Closest point on shapeB, in shape A's frame
	normal:       Vec3, // A to B normal in shape A's frame. Invalid if distance is zero.
	distance:     f32,  // The final distance, zero if overlapped
	iterations:   i32,  // Number of GJK iterations used
	simplexCount: i32,  // The number of simplexes stored in the simplex array
}

// Simplex vertex for debugging the GJK algorithm
SimplexVertex :: struct {
	wA:     Vec3, // support point in proxyA
	wB:     Vec3, // support point in proxyB
	w:      Vec3, // wB - wA
	a:      f32,  // barycentric coordinates
	indexA: i32,  // wA index
	indexB: i32,  // wB index
}

// Simplex from the GJK algorithm
Simplex :: struct {
	vertices: [4]SimplexVertex, // vertices
	count:    i32,              // number of valid vertices
}

// This describes the motion of a body/shape for TOI computation. Shapes are defined with respect to
// the body origin, which may not coincide with the center of mass. However, to support dynamics we
// must interpolate the center of mass position.
Sweep :: struct {
	localCenter: Vec3, // Local center of mass position
	c1:          Vec3, // Starting center of mass world position
	c2:          Vec3, // Ending center of mass world position
	q1:          Quat, // Starting world rotation
	q2:          Quat, // Ending world rotation
}

// Time of impact input
TOIInput :: struct {
	proxyA:      ShapeProxy, // The proxy for shape A
	proxyB:      ShapeProxy, // The proxy for shape B
	sweepA:      Sweep,      // The movement of shape A
	sweepB:      Sweep,      // The movement of shape B
	maxFraction: f32,        // Defines the sweep interval [0, tMax]
}

// Describes the TOI output
TOIState :: enum i32 {
	toiStateUnknown,
	toiStateFailed,
	toiStateOverlapped,
	toiStateHit,
	toiStateSeparated,
}

// Time of impact output.
TOIOutput :: struct {
	// The type of result.
	state: TOIState,

	// The hit point. A shared point if overlapped.
	point: Vec3,

	// The hit normal. Zero if overlapped.
	normal: Vec3,

	// The sweep time of the collision. 0 if overlapped.
	fraction: f32,

	// The final distance. 0 if overlapped.
	distance: f32,

	// Number of outer iterations.
	distanceIterations: i32,

	// Total number of push back iterations.
	pushBackIterations: i32,

	// Total number of root iterations.
	rootIterations: i32,

	// Indicates that the time of impact detected initial overlap and used a fallback sphere as a
	// last ditch effort to prevent tunneling.
	usedFallback: bool,
}

// A node in the dynamic tree. Siblings sit together at an even index so two nodes fit in a 64 byte
// cache line. The root is at index zero and index one always empty.
TreeNode :: struct {
	// The node bounding box
	aabb: AABB, // 24

	// bit 31 : 1 for leaf node
	// bit 30 : 1 for moved flag
	// bits 0-29 : index of the sibling pair node or the proxy id for a leaf
	flagIndex: u32, // 4

	// Anonymous union in C.
	using _: struct #raw_union {
		// The height of an internal node. A leaf has zero height.
		height: i32,

		// The shape index for a leaf. Truncated from proxy user data.
		shapeIndex: i32,
	}, // 4
}

// Separate storage for tree leaves.
TreeProxy :: struct {
	// User data is an index instead of void* because it is used internally as a shape index.
	userData: u64,

	// Category bits for collision filtering.
	categoryBits: u64,

	// The leaf node. NULL_INDEX for a free proxy.
	node: i32,

	// Next free proxy.
	next: i32,
}

// Dynamic tree version for compatibility testing.
DYNAMIC_TREE_VERSION :: 0x1D6F4C2A73B80E91

// The dynamic tree structure. This should be considered private data. It is placed here for
// performance reasons.
DynamicTree :: struct {
	// The dynamic tree version. Always the first field. Useful if the tree is serialized.
	version: u64,

	// Array of nodes. The root is at index zero and index 1 is empty. Otherwise siblings are
	// paired at even indices. Has holes for free node pairs.
	nodes: [^]TreeNode,

	// Parent index per node. The free list is interweaved.
	parents: [^]i32,

	// Proxy data split from node array as cold data.
	proxies: [^]TreeProxy,

	// Every allocated node has a lower index than this.
	nodeEnd: i32,

	// The allocated node space
	nodeCapacity: i32,

	// Free pairs below nodeEnd
	pairFreeList: i32,

	// Number of proxies created
	proxyCount: i32,

	// The allocated proxy space
	proxyCapacity: i32,

	// Proxy free list
	proxyFreeList: i32,

	// Array of nodes for rebuild.
	swapNodes: [^]TreeNode,

	// Leaf indices for rebuild
	leafIndices: [^]i32,

	// Leaves for the rebuild. May represent a proxy or a retained subtree.
	leafNodes: [^]TreeNode,

	// Leaf bounding boxes for rebuild
	leafBoxes: [^]AABB,

	// Leaf bounding box centers for rebuild
	leafCenters: [^]Vec3,

	// Bins for sorting during rebuild
	binIndices: [^]i32,

	// Allocated space for rebuilding
	rebuildCapacity: i32,

	// Rebuild orders the nodes so the children follow parents. Cache friendly for queries and
	// refitting. The order can be disrupted by proxy creation.
	dfsOrdered: bool,
}

// These are performance results returned by dynamic tree queries.
TreeStats :: struct {
	// Number of internal nodes visited during the query
	nodeVisits: i32,

	// Number of leaf nodes visited during the query
	leafVisits: i32,
}

// This function receives proxies found in the AABB query.
// @return true if the query should continue
TreeQueryCallbackFcn :: #type proc "c" (proxyId: i32, userData: u64, ctx: rawptr) -> bool

// This function receives the minimum distance squared so far and proxy to check in the closest
// query.
// @return minimum distance squared to user objects in the proxy
TreeQueryClosestCallbackFcn :: #type proc "c" (distanceSqrMin: f32, proxyId: i32, userData: u64, ctx: rawptr) -> f32

// This function receives clipped AABB cast input for a proxy. The function returns the new cast
// fraction.
// - return a value of 0 to terminate the cast
// - return a value less than input->maxFraction to clip the cast
// - return a value of input->maxFraction to continue the cast without clipping
TreeBoxCastCallbackFcn :: #type proc "c" (input: ^BoxCastInput, proxyId: i32, userData: u64, ctx: rawptr) -> f32

// This function receives clipped ray cast input for a proxy. The function returns the new ray
// fraction.
// - return a value of 0 to terminate the ray cast
// - return a value less than input->maxFraction to clip the ray
// - return a value of input->maxFraction to continue the ray cast without clipping
TreeRayCastCallbackFcn :: #type proc "c" (input: ^RayCastInput, proxyId: i32, userData: u64, ctx: rawptr) -> f32

// The plane between a character mover and a shape
PlaneResult :: struct {
	// Outward pointing plane.
	plane: Plane,

	// Closest point on the shape. May not be unique.
	point: Vec3,

	// The index of the mesh or height field triangle hit.
	triangleIndex: i32,

	// The index of the compound child shape.
	childIndex: i32,

	// The material index.
	materialIndex: i32,
}

// These are collision planes that can be fed to SolvePlanes. Normally this is assembled by the user
// from plane results in PlaneResult.
CollisionPlane :: struct {
	// The collision plane between the mover and some shape.
	plane: Plane,

	// Setting this to FLT_MAX makes the plane as rigid as possible. Lower values can make the plane
	// collision soft. Usually in meters.
	pushLimit: f32,

	// The push on the mover determined by SolvePlanes. Usually in meters.
	push: f32,

	// Indicates if ClipVector should clip against this plane. Should be false for soft collision.
	clipVelocity: bool,
}

// Result returned by SolvePlanes.
PlaneSolverResult :: struct {
	// The final relative translation.
	delta: Vec3,

	// The number of iterations used by the plane solver. For diagnostics.
	iterationCount: i32,
}

// Body plane result for movers.
BodyPlaneResult :: struct {
	// The shape id on the body.
	shapeId: ShapeId,

	// The plane result.
	result: PlaneResult,
}

// Body time of impact result for movers.
BodyTOIResult :: struct {
	// The hit point in world space.
	point: Pos,

	// The hit normal. Points from the body to the mover.
	normal: Vec3,

	// The sweep time of the collision. Returns 1 for a miss.
	fraction: f32,

	// The hit shape.
	shapeId: ShapeId,
}

// Used to collect collision planes for character movers. Return true to continue gathering planes.
PlaneResultFcn :: #type proc "c" (shapeId: ShapeId, plane: ^PlaneResult, planeCount: i32, ctx: rawptr) -> bool

// Used to filter shapes for shape casting character movers. Return true to accept the collision
MoverFilterFcn :: #type proc "c" (shapeId: ShapeId, ctx: rawptr) -> bool

// This holds the mass data computed for a shape.
MassData :: struct {
	// The shape mass
	mass: f32,

	// The local center of mass position.
	center: Vec3,

	// The inertia tensor about the shape center of mass.
	inertia: Matrix3,
}

// A solid sphere
Sphere :: struct {
	// The local center
	center: Vec3,

	// The radius
	radius: f32,
}

// A solid capsule can be viewed as two hemispheres connected by a cylinder.
Capsule :: struct {
	// Local center of the first hemisphere
	center1: Vec3,

	// Local center of the second hemisphere
	center2: Vec3,

	// The radius of the hemispheres
	radius: f32,
}

// A hull vertex. Identified by a half-edge with this vertex as its tail.
HullVertex :: struct {
	// A half-edge that has this vertex as the origin. Can be used along with edge twins and
	// winding order to traverse all the edges connected to this vertex.
	edge: u8,
}

// Half-edge for hull data structure
HullHalfEdge :: struct {
	// Next edge index CCW
	next: u8,

	// Twin edge index
	twin: u8,

	// index of origin vertex and point
	origin: u8,

	// Face to the left of this edge
	face: u8,
}

// A hull face. Hulls use a half-edge data structure, so a face can be determined from a single
// half-edge index.
HullFace :: struct {
	// An arbitrary half-edge on this face
	edge: u8,
}

// 64-bit hull version. Useful for validating serialized data.
HULL_VERSION :: 0x6B1E39D4A87C25F3

// A convex hull.
// @note This data structure has data hanging off the end and cannot be directly copied.
HullData :: struct {
	// Version must be first and match HULL_VERSION
	version: u64,

	// Hash of this hull (this field is zero when the hash is computed).
	hash: u64,

	// Axis-aligned box in local space.
	aabb: AABB,

	// Surface area, typically in squared meters.
	surfaceArea: f32,

	// Volume, typically in m^3.
	volume: f32,

	// The radius of the largest sphere at the center.
	innerRadius: f32,

	// The local centroid.
	center: Vec3,

	// The inertia tensor about the centroid.
	centralInertia: Matrix3,

	// The vertex count.
	vertexCount: i32,

	// Offset of the vertex array in bytes from the struct address.
	vertexOffset: i32,

	// Offset of the point array in bytes from the struct address.
	pointOffset: i32,

	// This is the half-edge count (double the edge count).
	edgeCount: i32,

	// Offset of the edge array in bytes from the struct address.
	edgeOffset: i32,

	// The face count. Hulls faces are convex polygons.
	faceCount: i32,

	// Offset of the face plane array in bytes from the struct address.
	planeOffset: i32,

	// Offset of the face array in bytes from the struct address.
	faceOffset: i32,

	// Offset of structure of array (SOA) vertices.
	soaVertexOffset: i32,

	// Offset of structure of array (SOA) unit normal vectors.
	soaNormalOffset: i32,

	// Offset of dot(n1, n2) for each full edge.
	edgeCosineOffset: i32,

	// The total number of bytes for this hull.
	byteCount: i32,

	// Explicit padding for determinism.
	padding: i32,
}

// Efficient box hull
BoxHull :: struct {
	// The embedded hull. So the offsets index into the arrays that follow.
	base:        HullData,
	boxVertices: [8]HullVertex,   // Box vertices.
	boxPoints:   [8]Vec3,         // Box points.
	boxEdges:    [24]HullHalfEdge, // Box half-edges.
	boxPlanes:   [6]Plane,        // Box face planes.
	boxFaces:    [6]HullFace,     // Box faces.
	padding:     [2]u8,           // Explicit padding.
	vx:          [8]f32,          // vertex x
	vy:          [8]f32,          // vertex y
	vz:          [8]f32,          // vertex z
	nx:          [8]f32,          // normal x, padded to multiple of 8
	ny:          [8]f32,          // normal y, padded to multiple of 8
	nz:          [8]f32,          // normal z, padded to multiple of 8
	edgeCosines: [12]f32,         // dot(n1, n2) for each full edge.
}

// This is used to create a re-usable collision mesh. No pointers are held to this data in
// MeshData. So all this data can be temporary.
MeshDef :: struct {
	// Triangle vertices.
	vertices: [^]Vec3,

	// Stride between vertices. Use 0 for contiguous vertices.
	stride: uint,

	// Triangle vertex indices. 3 for each triangle. CCW winding unless CW is indicated below.
	indices: [^]i32,

	// Triangle material index. 1 per triangle. Indexes into ShapeDef::materials. This allows
	// different run-time material data to be associated with different instances of this mesh.
	materialIndices: [^]u8,

	// Tolerance for vertex welding in length units.
	weldTolerance: f32,

	// The vertex count. Must be 3 or more.
	vertexCount: i32,

	// The triangle count. Must be 1 or more.
	triangleCount: i32,

	// Optionally weld nearby vertices.
	weldVertices: bool,

	// Use the median split instead of SAH to speed up mesh creation. Good for meshes that are
	// structured like a grid.
	useMedianSplit: bool,

	// Compute triangle adjacency information using shared edges
	identifyEdges: bool,

	// Input indices have clockWise winding order.
	clockWiseWinding: bool,
}

// 64-bit mesh version. Useful for validating serialized data.
MESH_VERSION :: 0x24AA0BF74682501D

// Triangle mesh edge flags. (Flag values, not a sequence; composite values are written out.)
MeshEdgeFlags :: enum i32 {
	concaveEdge1 = 0x01,
	concaveEdge2 = 0x02,
	concaveEdge3 = 0x04,

	inverseConcaveEdge1 = 0x10,
	inverseConcaveEdge2 = 0x20,
	inverseConcaveEdge3 = 0x40,

	allConcaveEdges = 0x07,

	flatEdge1 = 0x11,
	flatEdge2 = 0x22,
	flatEdge3 = 0x44,

	allFlatEdges = 0x77,
}

// A mesh triangle.
MeshTriangle :: struct {
	index1: i32, // Index of vertex 1.
	index2: i32, // Index of vertex 2.
	index3: i32, // Index of vertex 3.
}

// Indicates an isolated edge (treated as a cliff).
BOUNDARY_EDGE_ANGLE :: -128

// Mesh vertex flags. Used for ghost collision handling.
MeshVertexFlags :: enum i32 {
	flatVertex    = 0x01, // All edges are flat.
	concaveVertex = 0x02, // Any edge is concave.
}

// A mesh BVH node.
MeshNode :: struct {
	// The lower bound of the node AABB. Strategic placement for SIMD.
	lowerBound: Vec3,

	// Anonymous union of two bit fields in C (named `data`). Bits are allocated from the least
	// significant bit, as clang and MSVC do on little endian targets.
	data: struct #raw_union {
		// Internal node
		asNode: bit_field u32 {
			// Split axis. 0, 1, or 2.
			axis: u32 | 2,
			// Offset of the second child node.
			childOffset: u32 | 30,
		},

		// Leaf node
		asLeaf: bit_field u32 {
			// Aligned with axis above and has value of 3 if this is a leaf.
			type: u32 | 2,

			// The number of triangles for this leaf node.
			triangleCount: u32 | 30,
		},
	},

	// The upper bound of the node AABB.  Strategic placement for SIMD.
	upperBound: Vec3,

	// The index of the leaf triangles.
	triangleOffset: u32,
}

// This is a sorted triangle collision bounding volume hierarchy. Offsets are a byte count offset
// from the struct address.
// @note This struct has data hanging off the end and cannot be directly copied.
MeshData :: struct {
	// Version must be first.
	version: u64,

	// Hash of this mesh (this field is zero when the hash is computed)
	hash: u64,

	// The total number of bytes for this mesh.
	byteCount: i32,

	// Local axis-aligned box.
	bounds: AABB,

	// Combined surface area of all triangles. Single-sided.
	surfaceArea: f32,

	// The height of the bounding volume hierarchy.
	treeHeight: i32,

	// The number of degenerate triangles. Diagnostic.
	degenerateCount: i32,

	// Offset of the node array.
	nodeOffset: i32,

	// The number of BVH nodes.
	nodeCount: i32,

	// Offset of the vertex array.
	vertexOffset: i32,

	// The number of vertices.
	vertexCount: i32,

	// Offset of the triangle array.
	triangleOffset: i32,

	// The number of triangles.
	triangleCount: i32,

	// Offset of the material array.
	materialOffset: i32,

	// The number of materials.
	materialCount: i32,

	// Offset of the triangle flag array.
	flagsOffset: i32,

	// Offset to the edge neighbor angles.
	edgeAngleOffset: i32,

	// Offset of the vertex flag array.
	vertexFlagOffset: i32,

	// Offset the vertex neighbor angle ring.
	vertexRingOffset: i32,
}

// This allows mesh data to be re-used with different scales.
Mesh :: struct {
	// Immutable pointer to the mesh data.
	data: ^MeshData,

	// This scale may be non-uniform and have negative components. However, no component may be very
	// small in magnitude.
	scale: Vec3,
}

// Data used to create a height field. No pointers are held to this data.
HeightFieldDef :: struct {
	// Grid point heights. count = countX * countZ
	heights: [^]f32,

	// Grid cell material. A value of 0xFF is reserved for holes.
	// count = (countX - 1) * (countZ - 1)
	materialIndices: [^]u8,

	// The height field scale. All components must be positive values.
	scale: Vec3,

	// The number of grid lines along the x-axis.
	countX: i32,

	// The number of grid lines along the z-axis.
	countZ: i32,

	// Global minimum and maximum heights used for quantization. This is important if you want
	// height fields to be placed next to each other and line up exactly. In that case, both height
	// fields should use the same minimum and maximum heights. All height values are clamped to this
	// range. These values are in unscaled space.
	globalMinimumHeight: f32,

	// The maximum.
	globalMaximumHeight: f32,

	// Use clock-wise winding. This effectively inverts the height-field along the y-axis.
	clockwiseWinding: bool,
}

// This material index is used to designate holes in a height field.
HEIGHT_FIELD_HOLE :: 0xFF

// 64-bit height-field version. Useful for validating serialized data.
HEIGHT_FIELD_VERSION :: 0x5A69A297D7ACE1CD

// A height field with compressed storage.
// @note This data structure has data hanging off the end and cannot be directly copied.
HeightFieldData :: struct {
	// Version must be first and match HEIGHT_FIELD_VERSION
	version: u64,

	// Hash of this height field (this field is zero when the hash is computed).
	hash: u64,

	// The total number of bytes for this height field.
	byteCount: i32,

	// The local axis-aligned bounding box.
	aabb: AABB,

	// The minimum y value.
	minHeight: f32,

	// The maximum y value
	maxHeight: f32,

	// The quantization scale.
	heightScale: f32,

	// The overall scale.
	scale: Vec3,

	// The number of grid columns along the local x-axis.
	columnCount: i32,

	// The number of grid rows along the local z-axis.
	rowCount: i32,

	// Offset of the compressed height array in bytes from the struct address. u16, one per grid point.
	heightsOffset: i32,

	// Offset of the material index array in bytes from the struct address. u8, one per cell.
	materialOffset: i32,

	// Offset of the flag array in bytes from the struct address. u8, one per triangle.
	flagsOffset: i32,

	// Offset to the vertex ghost collision flag. Array of bits.
	vertexFlagOffset: i32,

	// Triangle winding.
	clockwise: u8,

	// Explicit padding.
	padding: [3]u8,
}

// Definition for a capsule in a compound shape.
CompoundCapsuleDef :: struct {
	// Local capsule.
	capsule: Capsule,

	// Material properties.
	material: SurfaceMaterial,
}

// Definition for a convex hull in a compound shape.
CompoundHullDef :: struct {
	// Shared hull.
	hull: ^HullData,

	// Transform of the shared hull into compound local space.
	transform: Transform,

	// Material properties.
	material: SurfaceMaterial,
}

// Definition for a triangle mesh in a compound shape.
CompoundMeshDef :: struct {
	// Shared mesh.
	meshData: ^MeshData,

	// Transform of the shared mesh into compound local space.
	transform: Transform,

	// Local space non-uniform mesh scale. May have negative components.
	scale: Vec3,

	// Material properties. This array must line up with the material indices on the triangles.
	materials: [^]SurfaceMaterial,

	// Number of materials.
	materialCount: i32,
}

// Definition for a sphere in a compound shape.
CompoundSphereDef :: struct {
	// Local sphere.
	sphere: Sphere,

	// Material properties.
	material: SurfaceMaterial,
}

// Definition for creating a compound shape. All this data is fully cloned into the run-time
// compound shape.
CompoundDef :: struct {
	// Capsule instances.
	capsules: [^]CompoundCapsuleDef,

	// Number of capsules.
	capsuleCount: i32,

	// Hulls instances.
	hulls: [^]CompoundHullDef,

	// Number of hull instances.
	hullCount: i32,

	// Mesh instances.
	meshes: [^]CompoundMeshDef,

	// Number of mesh instances.
	meshCount: i32,

	// Sphere instances.
	spheres: [^]CompoundSphereDef,

	// Number of spheres.
	sphereCount: i32,
}

// The baked compound version depends on the mesh and hull versions.
COMPOUND_VERSION :: u64(0x9E4B17D3A25C68F1) ~ u64(MESH_VERSION) ~ u64(HULL_VERSION)

// The data for a baked compound shape. This is a potentially large yet highly optimized data
// structure. It can contain thousands of child shapes, yet at runtime it populates into the world
// as a single shape in the runtime broad-phase. This data structure has data living off the end and
// must be accessed using offsets. Accessors are provided for user relevant data.
// Note: you don't need to use this to create runtime compounds. For runtime compounds you can add
// multiple shapes to a body using the regular shape creation functions.
CompoundData :: struct {
	// The compound version is always first.
	version: u64,

	// The total number of bytes for this compound.
	byteCount: i32,

	// Bounds of the tree.
	bounds: AABB,

	// Tree height for diagnostics.
	treeHeight: i32,

	// Offset of the tree node array in bytes from the struct address.
	nodeOffset: i32,

	// The number of tree nodes.
	nodeCount: i32,

	// Offset of the material array in bytes from the struct address.
	materialOffset: i32,

	// The number of materials.
	materialCount: i32,

	// Offset of the capsule array in bytes from the struct address.
	capsuleOffset: i32,

	// The number of capsules.
	capsuleCount: i32,

	// Offset of the hull instance array in bytes from the struct address.
	hullOffset: i32,

	// The number of hull instances.
	hullCount: i32,

	// The number of unique hulls. Diagnostic.
	sharedHullCount: i32,

	// Offset of the mesh instance array in bytes from the struct address.
	meshOffset: i32,

	// The number of mesh instances.
	meshCount: i32,

	// The number of unique meshes. Diagnostic.
	sharedMeshCount: i32,

	// Offset of the sphere array in bytes from the struct address.
	sphereOffset: i32,

	// The number of spheres.
	sphereCount: i32,
}

// A capsule that lives in a compound.
CompoundCapsule :: struct {
	// Local capsule.
	capsule: Capsule,

	// Index to a shared material.
	materialIndex: u16,

	// Padding for determinism.
	padding: u16,
}

// A hull that lives in a compound.
CompoundHull :: struct {
	// Pointer to the unique shared hull.
	hull: ^HullData,

	// The transform of this hull instance.
	transform: Transform,

	// Index to a shared material.
	materialIndex: u16,

	// Padding for determinism.
	padding: u16,
}

// A mesh with non-uniform scale that lives in a compound.
CompoundMesh :: struct {
	// Pointer to the unique shared mesh.
	meshData: ^MeshData,

	// The transform of this mesh instance.
	transform: Transform,

	// Non-uniform scale of this mesh instance.
	scale: Vec3,

	// This is used to access the surface material from GetCompoundMaterials. Requires an extra
	// level of indirection. materialIndex = materialIndices[triangle->materialIndex]
	materialIndices: [^]u16,

	// The number of materials. 1 for convex hapes.
	materialCount: i32,
}

// A sphere that lives in a compound.
CompoundSphere :: struct {
	// Local sphere.
	sphere: Sphere,

	// Index to a shared material.
	materialIndex: u16,

	// Padding for determinism.
	padding: u16,
}

// Child shape of a compound
ChildShape :: struct {
	// Tagged union (the tag is `type` below).
	using _: struct #raw_union {
		capsule: Capsule,   // Capsule.
		hull:    ^HullData, // Hull.
		mesh:    Mesh,      // Mesh.
		sphere:  Sphere,    // Sphere.
	},

	// Transform of the shape into compound local space.
	transform: Transform,

	// Material indices. Index 0 is used for convex shapes.
	materialIndices: [^]u16,

	// The number of materials. This is one for convex shapes. For meshes it is determined by the
	// maximum triangle material index.
	materialCount: i32,

	// The shape type (union tag).
	type: ShapeType,
}

// Callback for compound overlap queries.
CompoundQueryFcn :: #type proc "c" (compound: ^CompoundData, childIndex: i32, ctx: rawptr) -> bool

// A manifold point is a contact point belonging to a contact manifold. It holds details related to
// the geometry and dynamics of the contact points. Box3D uses speculative collision so some
// contact points may be separated. You may use the maxNormalImpulse to determine if there was an
// interaction during the time step.
ManifoldPoint :: struct {
	// Location of the contact point relative to the bodyA center of mass in world space.
	anchorA: Vec3,

	// Location of the contact point relative to the bodyB center of mass in world space.
	anchorB: Vec3,

	// The separation of the contact point, negative if penetrating
	separation: f32,

	// The impulse along the manifold normal vector. Since Box3D uses sub-stepping, this is result
	// from the final sub-step.
	normalImpulse: f32,

	// The total normal impulse applied across sub-stepping and restitution. This is important to
	// identify speculative contact points that had an interaction in the time step. This includes
	// the warm starting impulse, the sub-step delta impulse, and the restitution impulse.
	totalNormalImpulse: f32,

	// Relative normal velocity pre-solve. Negative when approaching. This is only computed if hit
	// events are enabled.
	normalVelocity: f32,

	// Cached separation used for contact recycling
	baseSeparation: f32,

	// Local point for matching. Uniquely identifies a contact point between two shapes
	featureId: u32,

	// Triangle index if one of the shapes is a mesh or height field
	triangleIndex: i32,

	// Did this contact point exist in the previous step?
	persisted: bool,

	// TriangleFeature
	triangleFeature: u8,

	// MeshContactFlags
	meshFlags: u8,
}

// A contact manifold describes the contact points between colliding shapes.
// @note Box3D uses speculative collision so some contact points may be separated.
Manifold :: struct {
	// The manifold points. There may be 1 to 4 valid points.
	points: [MAX_MANIFOLD_POINTS]ManifoldPoint,

	// The unit normal vector in world space, points from shape A to shape B
	normal: Vec3,

	// Central friction angular impulse (applied about the normal). This is the result for the final
	// internal sub-step.
	twistImpulse: f32,

	// Central friction linear impulse. This is the result for the final internal sub-step.
	frictionImpulse: Vec3,

	// Rolling resistance angular impulse. This is the result for the final internal sub-step.
	rollingImpulse: Vec3,

	// The number of contact points, will be 0 to 4
	pointCount: i32,
}

// Cached separating axis feature.
SeparatingFeature :: enum i32 {
	invalidAxis = 0,
	backsideAxis,
	faceAxisA,
	faceAxisB,
	edgePairAxis,
	closestPointsAxis,

	// These are for testing
	manualFaceAxisA,
	manualFaceAxisB,
	manualEdgePairAxis,
}

// Cached triangle feature.
TriangleFeature :: enum i32 {
	featureNone = 0,
	featureTriangleFace,
	featureHullFace,
	// v1-v2
	featureEdge1,
	// v2-v3
	featureEdge2,
	// v3-v1
	featureEdge3,
	featureVertex1,
	featureVertex2,
	featureVertex3,
}

// This gives debug information about how a contact point was generated.
MeshContactFlags :: enum i32 {
	meshContactHullFace = 0x01, // Normal is a hull face normal.
	meshContactSnapped  = 0x02, // The normal is snapped to the triangle normal.
	meshContactDeep     = 0x04, // The contact is considered deep (2 * linear slop).
}

// Separating axis test cache. Provides temporal acceleration of collision routines.
SATCache :: struct {
	// The separation when the cache is populated. Negative for overlap.
	separation: f32,

	// SeparatingFeature.
	type: u8,

	// Index of the feature on shape A.
	indexA: u8,

	// Index of the feature on shape B.
	indexB: u8,

	// Was the cache re-used?
	hit: u8,
}

// Contact points are always the result of two edges intersecting. It can be two edges of the same
// shape, which is just a shape vertex. Or a contact point can be the result of two edges crossing
// from different shapes. This is designed to support hull versus hull, but it is adapted to work
// with all shape types. The feature pair is used to identify contact points for temporal coherence
// and warm starting.
FeaturePair :: struct {
	// Incoming type (either edge on shape A or shape B)
	owner1: u8,
	// Incoming edge index (into associated shape array)
	index1: u8,
	// Outgoing type (either edge on shape A or shape B)
	owner2: u8,
	// Outgoing edge index (into associated shape array)
	index2: u8,
}

// A local manifold point and normal in frame A.
LocalManifoldPoint :: struct {
	// Local point in frame A.
	point: Vec3,

	// The contact point separation. Negative for overlap.
	separation: f32,

	// The feature pair for this point.
	pair: FeaturePair,

	// The triangle index when collide with a mesh or height-field.
	triangleIndex: i32,

	// TriangleFeature
	triangleFeature: u8,

	// MeshContactFlags
	meshFlags: u8,
}

// A local manifold with no dynamic information. Used by Collide functions.
LocalManifold :: struct {
	// Local normal in frame A.
	normal: Vec3,

	// The triangle normal.
	triangleNormal: Vec3,

	// The manifold points. From a point buffer.
	points: [^]LocalManifoldPoint,

	// The number of manifold points. Only bounded by the buffer capacity.
	pointCount: i32,

	// The index of the triangle.
	triangleIndex: i32,

	// The triangle feature involved.
	feature: TriangleFeature,
}

// These colors are used for debug draw and mostly match the named SVG colors.
// See https://www.rapidtables.com/web/color/index.html
// https://johndecember.com/html/spec/colorsvg.html
// https://upload.wikimedia.org/wikipedia/commons/2/2b/SVG_Recognized_color_keyword_names.svg
HexColor :: enum i32 {
	AliceBlue = 0xF0F8FF,
	AntiqueWhite = 0xFAEBD7,
	Aqua = 0x00FFFF,
	Aquamarine = 0x7FFFD4,
	Azure = 0xF0FFFF,
	Beige = 0xF5F5DC,
	Bisque = 0xFFE4C4,
	Black = 0x000000,
	BlanchedAlmond = 0xFFEBCD,
	Blue = 0x0000FF,
	BlueViolet = 0x8A2BE2,
	Brown = 0xA52A2A,
	Burlywood = 0xDEB887,
	CadetBlue = 0x5F9EA0,
	Chartreuse = 0x7FFF00,
	Chocolate = 0xD2691E,
	Coral = 0xFF7F50,
	CornflowerBlue = 0x6495ED,
	Cornsilk = 0xFFF8DC,
	Crimson = 0xDC143C,
	Cyan = 0x00FFFF,
	DarkBlue = 0x00008B,
	DarkCyan = 0x008B8B,
	DarkGoldenRod = 0xB8860B,
	DarkGray = 0xA9A9A9,
	DarkGreen = 0x006400,
	DarkKhaki = 0xBDB76B,
	DarkMagenta = 0x8B008B,
	DarkOliveGreen = 0x556B2F,
	DarkOrange = 0xFF8C00,
	DarkOrchid = 0x9932CC,
	DarkRed = 0x8B0000,
	DarkSalmon = 0xE9967A,
	DarkSeaGreen = 0x8FBC8F,
	DarkSlateBlue = 0x483D8B,
	DarkSlateGray = 0x2F4F4F,
	DarkTurquoise = 0x00CED1,
	DarkViolet = 0x9400D3,
	DeepPink = 0xFF1493,
	DeepSkyBlue = 0x00BFFF,
	DimGray = 0x696969,
	DodgerBlue = 0x1E90FF,
	FireBrick = 0xB22222,
	FloralWhite = 0xFFFAF0,
	ForestGreen = 0x228B22,
	Fuchsia = 0xFF00FF,
	Gainsboro = 0xDCDCDC,
	GhostWhite = 0xF8F8FF,
	Gold = 0xFFD700,
	GoldenRod = 0xDAA520,
	Gray = 0x808080,
	Green = 0x008000,
	GreenYellow = 0xADFF2F,
	HoneyDew = 0xF0FFF0,
	HotPink = 0xFF69B4,
	IndianRed = 0xCD5C5C,
	Indigo = 0x4B0082,
	Ivory = 0xFFFFF0,
	Khaki = 0xF0E68C,
	Lavender = 0xE6E6FA,
	LavenderBlush = 0xFFF0F5,
	LawnGreen = 0x7CFC00,
	LemonChiffon = 0xFFFACD,
	LightBlue = 0xADD8E6,
	LightCoral = 0xF08080,
	LightCyan = 0xE0FFFF,
	LightGoldenRodYellow = 0xFAFAD2,
	LightGray = 0xD3D3D3,
	LightGreen = 0x90EE90,
	LightPink = 0xFFB6C1,
	LightSalmon = 0xFFA07A,
	LightSeaGreen = 0x20B2AA,
	LightSkyBlue = 0x87CEFA,
	LightSlateGray = 0x778899,
	LightSteelBlue = 0xB0C4DE,
	LightYellow = 0xFFFFE0,
	Lime = 0x00FF00,
	LimeGreen = 0x32CD32,
	Linen = 0xFAF0E6,
	Magenta = 0xFF00FF,
	Maroon = 0x800000,
	MediumAquaMarine = 0x66CDAA,
	MediumBlue = 0x0000CD,
	MediumOrchid = 0xBA55D3,
	MediumPurple = 0x9370DB,
	MediumSeaGreen = 0x3CB371,
	MediumSlateBlue = 0x7B68EE,
	MediumSpringGreen = 0x00FA9A,
	MediumTurquoise = 0x48D1CC,
	MediumVioletRed = 0xC71585,
	MidnightBlue = 0x191970,
	MintCream = 0xF5FFFA,
	MistyRose = 0xFFE4E1,
	Moccasin = 0xFFE4B5,
	NavajoWhite = 0xFFDEAD,
	Navy = 0x000080,
	OldLace = 0xFDF5E6,
	Olive = 0x808000,
	OliveDrab = 0x6B8E23,
	Orange = 0xFFA500,
	OrangeRed = 0xFF4500,
	Orchid = 0xDA70D6,
	PaleGoldenRod = 0xEEE8AA,
	PaleGreen = 0x98FB98,
	PaleTurquoise = 0xAFEEEE,
	PaleVioletRed = 0xDB7093,
	PapayaWhip = 0xFFEFD5,
	PeachPuff = 0xFFDAB9,
	Peru = 0xCD853F,
	Pink = 0xFFC0CB,
	Plum = 0xDDA0DD,
	PowderBlue = 0xB0E0E6,
	Purple = 0x800080,
	RebeccaPurple = 0x663399,
	Red = 0xFF0000,
	RosyBrown = 0xBC8F8F,
	RoyalBlue = 0x4169E1,
	SaddleBrown = 0x8B4513,
	Salmon = 0xFA8072,
	SandyBrown = 0xF4A460,
	SeaGreen = 0x2E8B57,
	SeaShell = 0xFFF5EE,
	Sienna = 0xA0522D,
	Silver = 0xC0C0C0,
	SkyBlue = 0x87CEEB,
	SlateBlue = 0x6A5ACD,
	SlateGray = 0x708090,
	Snow = 0xFFFAFA,
	SpringGreen = 0x00FF7F,
	SteelBlue = 0x4682B4,
	Tan = 0xD2B48C,
	Teal = 0x008080,
	Thistle = 0xD8BFD8,
	Tomato = 0xFF6347,
	Turquoise = 0x40E0D0,
	Violet = 0xEE82EE,
	Wheat = 0xF5DEB3,
	White = 0xFFFFFF,
	WhiteSmoke = 0xF5F5F5,
	Yellow = 0xFFFF00,
	YellowGreen = 0x9ACD32,

	Box2DRed = 0xDC3132,
	Box2DBlue = 0x30AEBF,
	Box2DGreen = 0x8CC924,
	Box2DYellow = 0xFFEE8C,
}

// Debug draw material preset. Optionally packed into the unused high byte of a HexColor (or
// SurfaceMaterial::customColor) to drive the renderer's PBR roughness and metalness. The low 24
// bits stay RGB, so a plain 0xRRGGBB color reads as debugMaterialDefault and keeps the renderer's
// per-body-type look.
DebugMaterial :: enum i32 {
	debugMaterialDefault = 0,
	debugMaterialMatte,
	debugMaterialSoft,
	debugMaterialDead,
	debugMaterialGlossy,
	debugMaterialMetallic,
}

// Pack an RGB color with a material preset for debug draw. The preset rides in the high byte where
// the color converters ignore it.
@(require_results)
MakeDebugColor :: proc "contextless" (rgb: HexColor, material: DebugMaterial) -> u32 {
	return (u32(rgb) & 0x00FFFFFF) | (u32(material) << 24)
}

// This is sent to the user for debug shape creation. The user should know the type in case they
// have custom sphere or capsule rendering.
DebugShape :: struct {
	// Shape id.
	shapeId: ShapeId,

	// Shape type.
	type: ShapeType,

	// Tagged union (the tag is `type`).
	using _: struct #raw_union {
		capsule:    ^Capsule,         // Capsule shape.
		compound:   ^CompoundData,    // Compound shape.
		heightField: ^HeightFieldData, // Height-field shape.
		hull:       ^HullData,        // Convex hull shape.
		mesh:       ^Mesh,            // Mesh shape with scale.
		sphere:     ^Sphere,          // Sphere shape.
	},
}

// This struct is passed to World_Draw to draw a debug view of the simulation world. Callbacks
// receive world coordinates. In large world mode the translation is double precision so it stays
// accurate far from the origin. Shift into your own camera frame inside the callbacks.
DebugDraw :: struct {
	// Draws a user shape. The userShape pointer is owned by the application and is known to Box3D
	// as an opaque pointer returned from CreateDebugShapeCallback. When this is called the drawn
	// shape has passed a culling test against drawingBounds below.
	DrawShapeFcn: proc "c" (userShape: rawptr, transform: WorldTransform, color: HexColor, userContext: rawptr),

	// Draw a line segment.
	DrawSegmentFcn: proc "c" (p1: Pos, p2: Pos, color: HexColor, userContext: rawptr),

	// Draw a transform. Choose your own length scale.
	DrawTransformFcn: proc "c" (transform: WorldTransform, userContext: rawptr),

	// Draw a point.
	DrawPointFcn: proc "c" (p: Pos, size: f32, color: HexColor, userContext: rawptr),

	// Draw a sphere.
	DrawSphereFcn: proc "c" (p: Pos, radius: f32, color: HexColor, alpha: f32, userContext: rawptr),

	// Draw a capsule.
	DrawCapsuleFcn: proc "c" (p1: Pos, p2: Pos, radius: f32, color: HexColor, alpha: f32, userContext: rawptr),

	// Draw a bounding box.
	DrawBoundsFcn: proc "c" (aabb: AABB, color: HexColor, userContext: rawptr),

	// Draw an oriented box.
	DrawBoxFcn: proc "c" (extents: Vec3, transform: WorldTransform, color: HexColor, userContext: rawptr),

	// Draw a string in world space
	DrawStringFcn: proc "c" (p: Pos, s: cstring, color: HexColor, userContext: rawptr),

	// World bounds to use for debug draw
	drawingBounds: AABB,

	// Scale to use when drawing forces
	forceScale: f32,

	// Global scaling for joint drawing
	jointScale: f32,

	// Option to draw shapes
	drawShapes: bool,

	// Option to draw joints
	drawJoints: bool,

	// Option to draw additional information for joints
	drawJointExtras: bool,

	// Option to draw the bounding boxes for shapes
	drawBounds: bool,

	// Option to draw the mass and center of mass of dynamic bodies
	drawMass: bool,

	// Option to draw the sleep information for dynamic and kinematic bodies
	drawSleep: bool,

	// Option to draw body names
	drawBodyNames: bool,

	// Option to draw contact points
	drawContacts: bool,

	// Draw contact anchor A or B
	drawAnchorA: bool,

	// Option to visualize the graph coloring used for contacts and joints
	drawGraphColors: bool,

	// Option to draw contact features
	drawContactFeatures: bool,

	// Option to draw contact normals
	drawContactNormals: bool,

	// Option to draw contact normal forces
	drawContactForces: bool,

	// Option to draw islands as bounding boxes
	drawIslands: bool,

	// User context that is passed as an argument to drawing callback functions (C name: context)
	userContext: rawptr,
}

@(default_calling_convention="c", link_prefix="b3")
foreign lib {
	// Helper to get a string for a task type.
	GetTaskTypeName :: proc(type: TaskType) -> cstring ---

	// Use this to initialize your world definition
	DefaultWorldDef :: proc() -> WorldDef ---

	// Use this to initialize your body definition
	DefaultBodyDef :: proc() -> BodyDef ---

	// Use this to initialize your shape definition
	DefaultShapeDef :: proc() -> ShapeDef ---

	// Use this to initialize your filter
	DefaultFilter :: proc() -> Filter ---

	// Use this to initialize your surface material
	DefaultSurfaceMaterial :: proc() -> SurfaceMaterial ---

	// Use this to initialize your joint definition
	DefaultDistanceJointDef :: proc() -> DistanceJointDef ---

	// Use this to initialize your joint definition
	DefaultMotorJointDef :: proc() -> MotorJointDef ---

	// Use this to initialize your joint definition
	DefaultMoverJointDef :: proc() -> MoverJointDef ---

	// Use this to initialize your joint definition
	DefaultPogoJointDef :: proc() -> PogoJointDef ---

	// Use this to initialize your joint definition
	DefaultFilterJointDef :: proc() -> FilterJointDef ---

	// Use this to initialize your joint definition
	DefaultParallelJointDef :: proc() -> ParallelJointDef ---

	// Use this to initialize your joint definition.
	DefaultMotionLockJointDef :: proc() -> MotionLockJointDef ---

	// Use this to initialize your joint definition
	DefaultPrismaticJointDef :: proc() -> PrismaticJointDef ---

	// Use this to initialize your joint definition.
	DefaultRevoluteJointDef :: proc() -> RevoluteJointDef ---

	// Use this to initialize your joint definition.
	DefaultSphericalJointDef :: proc() -> SphericalJointDef ---

	// Use this to initialize your joint definition.
	DefaultTireJointDef :: proc() -> TireJointDef ---

	// Use this to initialize your joint definition
	DefaultWeldJointDef :: proc() -> WeldJointDef ---

	// Use this to initialize your joint definition
	DefaultWheelJointDef :: proc() -> WheelJointDef ---

	// Use this to initialize your explosion definition
	DefaultExplosionDef :: proc() -> ExplosionDef ---

	// Use this to initialize your query filter
	DefaultQueryFilter :: proc() -> QueryFilter ---

	// Get the visualization color assigned to a constraint graph color slot. The last index
	// (GRAPH_COLOR_COUNT - 1) is the overflow color.
	GetGraphColor :: proc(index: i32) -> HexColor ---

	// Create a debug draw struct with default values.
	DefaultDebugDraw :: proc() -> DebugDraw ---
}
