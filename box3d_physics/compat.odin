package box3d_odin

// Small differences between the Box3D the samples were written against and vendor:box3d: world transforms are a type of their own there
// (a double precision build would have f64 positions), the framework draws in single precision.

import b3 "vendor:box3d"

Tf :: proc "contextless" (t: b3.WorldTransform) -> b3.Transform {
    return {p = {f32(t.p.x), f32(t.p.y), f32(t.p.z)}, q = t.q}
}

WorldTf :: proc "contextless" (t: b3.Transform) -> b3.WorldTransform {
    return {p = {b3.Pos(t.p).x, b3.Pos(t.p).y, b3.Pos(t.p).z}, q = t.q}
}

PosToVec3 :: proc "contextless" (p: b3.Pos) -> Vec3 {
    return {f32(p.x), f32(p.y), f32(p.z)}
}

// vendor:box3d declares procs on hull, mesh, height field and compound data as `#by_ptr x: T`: a call with `x^` passes a COPY of the header and loses the
// arrays behind it. These take the pointer and call the same C functions.
GetCompoundSphere :: proc(compound: ^b3.CompoundData, index: i32) -> b3.CompoundSphere {
    f := cast(proc "c" (^b3.CompoundData, i32) -> b3.CompoundSphere)b3.GetCompoundSphere
    return f(compound, index)
}

GetCompoundCapsule :: proc(compound: ^b3.CompoundData, index: i32) -> b3.CompoundCapsule {
    f := cast(proc "c" (^b3.CompoundData, i32) -> b3.CompoundCapsule)b3.GetCompoundCapsule
    return f(compound, index)
}

GetCompoundHull :: proc(compound: ^b3.CompoundData, index: i32) -> b3.CompoundHull {
    f := cast(proc "c" (^b3.CompoundData, i32) -> b3.CompoundHull)b3.GetCompoundHull
    return f(compound, index)
}

GetCompoundMesh :: proc(compound: ^b3.CompoundData, index: i32) -> b3.CompoundMesh {
    f := cast(proc "c" (^b3.CompoundData, i32) -> b3.CompoundMesh)b3.GetCompoundMesh
    return f(compound, index)
}

GetCompoundChild :: proc(compound: ^b3.CompoundData, index: i32) -> b3.ChildShape {
    f := cast(proc "c" (^b3.CompoundData, i32) -> b3.ChildShape)b3.GetCompoundChild
    return f(compound, index)
}

ComputeHullMass :: proc(hull: ^b3.HullData, density: f32) -> b3.MassData {
    f := cast(proc "c" (^b3.HullData, f32) -> b3.MassData)b3.ComputeHullMass
    return f(hull, density)
}

ComputeHullAABB :: proc(hull: ^b3.HullData, transform: b3.Transform) -> b3.AABB {
    f := cast(proc "c" (^b3.HullData, b3.Transform) -> b3.AABB)b3.ComputeHullAABB
    return f(hull, transform)
}

ComputeMeshAABB :: proc(mesh: ^b3.MeshData, transform: b3.Transform, scale: Vec3) -> b3.AABB {
    f := cast(proc "c" (^b3.MeshData, b3.Transform, Vec3) -> b3.AABB)b3.ComputeMeshAABB
    return f(mesh, transform, scale)
}

ComputeCompoundAABB :: proc(compound: ^b3.CompoundData, transform: b3.Transform) -> b3.AABB {
    f := cast(proc "c" (^b3.CompoundData, b3.Transform) -> b3.AABB)b3.ComputeCompoundAABB
    return f(compound, transform)
}

CloneAndTransformHull :: proc(hull: ^b3.HullData, transform: b3.Transform, scale: Vec3) -> ^b3.HullData {
    f := cast(proc "c" (^b3.HullData, b3.Transform, Vec3) -> ^b3.HullData)b3.CloneAndTransformHull
    return f(hull, transform, scale)
}

CloneHull :: proc(hull: ^b3.HullData) -> ^b3.HullData {
    f := cast(proc "c" (^b3.HullData) -> ^b3.HullData)b3.CloneHull
    return f(hull)
}
