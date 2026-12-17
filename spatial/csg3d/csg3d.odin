// Constructive solid geometry without meshes: a tree of convex primitives joined by union, intersection and subtraction. Ask a point whether it is inside, a ray where it enters
// and leaves, a node for its bounds. Nothing is allocated: the nodes live in a buffer the caller gives (`CsgInit`), a full buffer fails (`ok` false) instead of growing.
package csg3d

import "core:math/linalg"
import gm "../geometry3d"

vec3 :: gm.vec3

// The primitive of a leaf; a PLANE is the half space behind it (`dot(normal, p) <= distance`, open to infinity)
Shape :: enum u8 {SPHERE, BOX, OBB, CAPSULE, PLANE}

Op :: enum u8 {LEAF, UNION, INTERSECT, SUBTRACT}

// A node of the tree: a leaf holds one primitive, the others join `left` and `right` (node indices); subtract is left minus right
Node :: struct {
    op:      Op,
    shape:   Shape,
    left:    i32,
    right:   i32,
    sphere:  gm.Sphere,
    box:     gm.Box,
    obb:     gm.Obb,
    capsule: gm.Capsule,
    plane:   gm.Plane,
}

// A tree in a caller's buffer. Make nodes with the `Csg*` procs, each gives the index of the new node; a node can be used in only one parent (the tree has no sharing)
Csg :: struct {
    nodes: []Node,
    count: int,
}

NONE :: i32(-1)

// The largest number of entering and leaving pairs of a ray that CsgRaycast and CsgRayIntervals keep for one node
MAX_PAIRS :: 16

CsgInit :: proc(csg: ^Csg, buffer: []Node) {
    csg.nodes = buffer
    csg.count = 0
}

CsgClear :: proc(csg: ^Csg) {
    csg.count = 0
}

@(private)
add :: proc(csg: ^Csg, node: Node) -> i32 {
    if csg.count >= len(csg.nodes) { return NONE }
    csg.nodes[csg.count] = node
    csg.count += 1
    return i32(csg.count - 1)
}

CsgSphere :: proc(csg: ^Csg, s: gm.Sphere) -> i32 {
    return add(csg, {op = .LEAF, shape = .SPHERE, sphere = s, left = NONE, right = NONE})
}

CsgBox :: proc(csg: ^Csg, b: gm.Box) -> i32 {
    return add(csg, {op = .LEAF, shape = .BOX, box = b, left = NONE, right = NONE})
}

CsgObb :: proc(csg: ^Csg, o: gm.Obb) -> i32 {
    return add(csg, {op = .LEAF, shape = .OBB, obb = o, left = NONE, right = NONE})
}

CsgCapsule :: proc(csg: ^Csg, c: gm.Capsule) -> i32 {
    return add(csg, {op = .LEAF, shape = .CAPSULE, capsule = c, left = NONE, right = NONE})
}

// The half space behind a plane (the side its normal points away from)
CsgPlane :: proc(csg: ^Csg, p: gm.Plane) -> i32 {
    return add(csg, {op = .LEAF, shape = .PLANE, plane = p, left = NONE, right = NONE})
}

@(private)
join :: proc(csg: ^Csg, op: Op, a, b: i32) -> i32 {
    if a == NONE || b == NONE { return NONE }
    return add(csg, {op = op, left = a, right = b})
}

CsgUnion :: proc(csg: ^Csg, a, b: i32) -> i32 { return join(csg, .UNION, a, b) }

CsgIntersect :: proc(csg: ^Csg, a, b: i32) -> i32 { return join(csg, .INTERSECT, a, b) }

// `a` without what `b` covers
CsgSubtract :: proc(csg: ^Csg, a, b: i32) -> i32 { return join(csg, .SUBTRACT, a, b) }

// Is the point inside the solid of the node (the surface counts as inside)
CsgContains :: proc(csg: ^Csg, node: i32, p: vec3) -> bool {
    n: ^Node = &csg.nodes[node]
    switch n.op {
    case .UNION: return CsgContains(csg, n.left, p) || CsgContains(csg, n.right, p)
    case .INTERSECT: return CsgContains(csg, n.left, p) && CsgContains(csg, n.right, p)
    case .SUBTRACT: return CsgContains(csg, n.left, p) && !CsgContains(csg, n.right, p)
    case .LEAF:
        switch n.shape {
        case .SPHERE: return gm.ContainsSpherePoint(n.sphere, p)
        case .BOX: return gm.ContainsBoxPoint(n.box, p)
        case .OBB: return gm.ContainsObbPoint(n.obb, p)
        case .CAPSULE: return gm.ContainsCapsulePoint(n.capsule, p)
        case .PLANE: return linalg.dot(n.plane.normal, p) <= n.plane.distance
        }
    }
    return false
}

// What a half space gives as a bound: far beyond any scene
HUGE :: f32(1e9)

// A box around the solid of the node (a subtraction keeps the bounds of its left side, an intersection the overlap; a half space is unbounded: HUGE)
CsgBounds :: proc(csg: ^Csg, node: i32) -> gm.Box {
    n: ^Node = &csg.nodes[node]
    switch n.op {
    case .UNION: return gm.BoxMerge(CsgBounds(csg, n.left), CsgBounds(csg, n.right))
    case .SUBTRACT: return CsgBounds(csg, n.left)
    case .INTERSECT:
        a: gm.Box = CsgBounds(csg, n.left)
        b: gm.Box = CsgBounds(csg, n.right)
        return {{max(a.min.x, b.min.x), max(a.min.y, b.min.y), max(a.min.z, b.min.z)}, {min(a.max.x, b.max.x), min(a.max.y, b.max.y), min(a.max.z, b.max.z)}}
    case .LEAF:
        switch n.shape {
        case .SPHERE: return gm.SphereBounds(n.sphere)
        case .BOX: return n.box
        case .OBB: return gm.ObbBounds(n.obb)
        case .CAPSULE: return gm.CapsuleBounds(n.capsule)
        case .PLANE: return {{-HUGE, -HUGE, -HUGE}, {HUGE, HUGE, HUGE}}
        }
    }
    return {}
}

// How many nodes are in use
CsgCount :: proc(csg: ^Csg) -> int {
    return csg.count
}
