# Draft: `vendor:box3d` binding bugs

Draft of an issue for the Odin repository (`odin-lang/Odin`). Not filed yet. Found while porting the Box3D samples against `vendor:box3d`; the three bugs below are in the Odin binding, not in Box3D. A second section lists what the vendored version lacks, as context.

Title: `vendor:box3d`: wrong `LocalManifold.points`, wrong `InvMulQuat`, `#by_ptr` on hull/mesh/compound copies the struct

## 1. `LocalManifold.points` is a struct, the C type is a pointer

`vendor/box3d/box3d_types.odin`:

```odin
LocalManifold :: struct {
	normal: Vec3,
	triangleNormal: Vec3,
	// The manifold points. From a point buffer.
	points: LocalManifoldPoint,   // <- value
	pointCount: i32,
	...
}
```

C (`b3LocalManifold`, `types.h`):

```c
b3Vec3 normal;
b3Vec3 triangleNormal;
b3LocalManifoldPoint* points;     // pointer to the caller's buffer
int pointCount;
```

Effect: the struct has the wrong size and every field after `points` has the wrong offset. The `b3Collide*` procs take `manifold: ^LocalManifold` plus a `capacity`, and write the points through the pointer, so the caller cannot even provide the buffer.

Fix: `points: [^]LocalManifoldPoint`.

Check: `size_of(LocalManifold)` against `sizeof(b3LocalManifold)` from a C program.

## 2. `InvMulQuat` computes the wrong quaternion

`vendor/box3d/box3d_math.odin`:

```odin
InvMulQuat :: proc "c" (q1, q2: Quat) -> Quat {
	t1 := Cross(q2.xyz, q1.xyz)
	t2 := t1 * q1.w + q2.xyz
	t3 := t2 * q2.w - q1.xyz
	return quaternion(x=t3.x, y=t3.y, z=t3.z, w=q1.w * q2.w + Dot(q1.xyz, q2.xyz))
}
```

C (`math_functions.h`):

```c
b3Vec3 t1 = b3Cross( q2.v, q1.v );
b3Vec3 t2 = b3MulAdd( t1, q1.s, q2.v );   // t1 + q1.s * q2.v
b3Vec3 t3 = b3MulSub( t2, q2.s, q1.v );   // t2 - q2.s * q1.v
q = { t3, q1.s * q2.s + b3Dot( q1.v, q2.v ) };
```

The Odin version scales `t1` (not `q2.xyz`) by `q1.w`, and scales the whole of `t2` by `q2.w` instead of only `q1.xyz`. The result of `InvMulQuat(q, q)` is not the identity, and for non unit inputs the result is no longer unit length.

Callers: `InvMulTransforms`, `InvMulWorldTransforms` (relative transforms of every joint and contact).

Fix:

```odin
t1 := Cross(q2.xyz, q1.xyz)
t2 := t1 + q1.w * q2.xyz
t3 := t2 - q2.w * q1.xyz
```

Check: `InvMulQuat(q, q)` must be `{0, 0, 0, 1}` for a unit `q`.

## 3. `#by_ptr` on procs that take hull, mesh, height field and compound data

Examples (`box3d_collision.odin`): `CloneHull`, `CloneAndTransformHull`, `CollideHullAndSphere`, `CollideHullAndCapsule`, `CollideHulls`, `CollideTriangleAndHull`, `GetHeight(#by_ptr mesh: MeshData)`, `GetCompoundChild`, `QueryCompound`, `GetCompoundCapsule`, `GetCompoundHull`, `GetCompoundMesh`, `GetCompoundSphere`, `GetCompoundMaterials`.

The C parameters are `const b3HullData*`, `const b3MeshData*`, `const b3CompoundData*`. These structs are a fixed header followed by a variable length tail (vertices, edges, faces, planes, tree nodes, children) in the same allocation, addressed by byte offsets from the header.

`#by_ptr x: T` takes a value of type `T` and passes a pointer to a copy. The copy has only `size_of(T)` bytes, so the callee reads the tail from the stack beyond the copy. The call compiles and runs and returns garbage or crashes. The create procs (`CreateHullShape`, `CreateMeshShape`, `CreateBakedCompoundShape`) already use `^HullData` and are fine.

Fix: take `^HullData`, `^MeshData`, `^HeightFieldData` and `^CompoundData` in all of the procs above.

Minimal reproduction without Box3D. C's `memset` returns the pointer it was given, so it shows which pointer a `#by_ptr` parameter passes. On Windows it prints `false`: the callee got the address of a copy, 4 bytes below the block.

```odin
package main

import "core:c"
import "core:fmt"

// A C struct in the style of b3HullData: a fixed header, the variable tail follows in the same allocation.
Header :: struct {
	count: i32,
}

when ODIN_OS == .Windows {
	foreign import lib "system:ucrt.lib"
} else {
	foreign import lib "system:c"
}

foreign lib {
	// void* memset(void* dest, int value, size_t count) returns `dest`; declared like the binding declares `const b3HullData*`
	@(link_name = "memset")
	memset_by_ptr :: proc(#by_ptr dest: Header, value: c.int, count: c.size_t) -> rawptr ---
}

main :: proc() {
	block: [12]u8 = {1, 0, 0, 0, 10, 20, 30, 40, 50, 60, 70, 80} // header + 8 bytes of tail
	header: ^Header = cast(^Header)&block
	got: rawptr = memset_by_ptr(header^, 0, 0) // count 0: nothing is written
	fmt.println("callee saw the original block:", got == rawptr(&block))
}
```

Check: build a box hull with `MakeBoxHull`, call `CollideHulls` through the binding and compare the manifold with the C result. With `#by_ptr` the points differ.

## Reproduction notes

- Found by comparing the binding with the headers of Box3D commit `804557e` and by the layout test below; the formulas and layouts in sections 1 and 2 were read from both sources side by side. The wrong results of section 3 were seen in the samples; the program in section 3 shows the cause without Box3D.
- A binding with all three fixes, plus a test that compares `size_of` and `offset_of` of every struct against the C compiler, is in `box3d_physics/box3d/` (`abi_test.odin`). It can serve as a starting point for a patch.

## Context: what the vendored Box3D lacks

The library in `vendor:box3d` is the 29 July 2026 version of Box3D. Compared with the current upstream it has no:

- mover, pogo, tire and motion lock joints
- buoyancy
- `Hull2D`
- `CollideMesh*` procs
- `safetyFactor` and the restitution settings
- spring torque limit
- `GetHullEdgeCosines` and triangle feature data

This is not a binding bug, but it decides whether the samples can use the vendored version. Updating the vendored library and the binding together would be best, ideally with a layout test like the one above so bugs 1 to 3 cannot come back.

## Before filing

- [x] Re-checked against `origin/master` on 2026-12-21: `vendor/box3d` is unchanged since the local checkout, so `LocalManifold.points`, `InvMulQuat` and the `#by_ptr` hull, mesh and compound procs are all still as described.
- [x] Layout numbers (Box3D commit `804557e`, clang, 64 bit): C `sizeof(b3LocalManifold)` = 48, `offsetof(points)` = 24, `offsetof(pointCount)` = 32 (`points` is an 8 byte pointer). `vendor:box3d` on Odin master: `size_of(LocalManifold)` = 80, `offset_of(pointCount)` = 48 (the 28 byte point struct is inline). The C program prints those three values after `#include "box3d/box3d.h"`.
- [ ] Decide whether to send three issues or one pull request with the fixes.
