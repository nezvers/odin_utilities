# Samples that need a newer Box3D than vendor:box3d

vendor:box3d is the Box3D of 29 July 2026. These samples of the newer repository use API that it does not have, so they are not part of the browser.

Bodies / Spinning Capsule: World_SetIsotropicInertiaTolerance, World_GetIsotropicInertiaTolerance (sample_bodies.cpp)
- Character / Dynamic Mover: CreateMoverJoint, CreatePogoJoint (MoverJoint_*, PogoJoint_*); sample_character.cpp
- Vehicle / Wagon: CreateTireJoint (TireJoint_*), CreateMotionLockJoint; sample_vehicle.cpp
- Benchmark / Buoyancy: Shape_ApplyBuoyancy; benchmarks.c
- Ragdoll / Buoyancy: Shape_ApplyBuoyancy; sample_ragdoll.cpp
- Manifold / Ghost Oracle: CollideMeshAndHull; ghost_oracle.c
Collision / Hull 2D: Hull2D, SimplifyHull2D, Point2D, Hull2DFlags, sample_collision.cpp
- Manifold / Hull Ghost Manifold: CollideMeshAndHull; sample_manifold.cpp
- Manifold / Sphere Ghost Manifold: CollideMeshAndSphere; sample_manifold.cpp
Continuous / Safety Factor: BodyDef.safetyFactor (no per body CCD safety factor in vendor), sample_continuous.cpp
Shapes / Buoyancy: Shape_ApplyBuoyancy; sample_shapes.cpp
Shapes / Single Buoyancy: Shape_ApplyBuoyancy; sample_shapes.cpp
