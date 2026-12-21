package isosurface3d

// A window onto a world that is larger than the field: the window moves by `shift` samples, the content moves the other way, the samples that leave are given to `unload`
// (to save them) and the new ones come from `load` (to generate or read them). Both get the index in the array (x, y, z) that the sample has in the old (unload) or the new (load)
// position; you keep the world position of the window's corner yourself and add `shift` to it. With `materials` (one id per sample) they move too, and the callbacks carry
// them. Everything the window shows moved in the array, so every chunk is dirty afterwards (or shift your chunk caches by a whole number of chunks and give the window a shift of
// the same size). The brush and the other edits work on the window as before.
//
// Limits: a shift as large as the window loads everything (the unload then gets every sample); there is no store behind it, the callbacks are yours.
IsoSurfaceScroll :: proc(
    field: []f32, size: Vec3i, shift: Vec3i, user: rawptr,
    unload: proc(user: rawptr, x, y, z: int, value: f32, material: u8), load: proc(user: rawptr, x, y, z: int) -> (value: f32, material: u8),
    materials: []u8 = nil,
) {
    assert(len(field) >= size.x * size.y * size.z)
    assert(materials == nil || len(materials) >= len(field))
    if shift == {0, 0, 0} { return }
    leaves :: proc(p: Vec3i, size: Vec3i, shift: Vec3i) -> bool {
        n: Vec3i = p - shift
        return n.x < 0 || n.y < 0 || n.z < 0 || n.x >= size.x || n.y >= size.y || n.z >= size.z
    }
    if unload != nil {
        for z in 0 ..< size.z {
            for y in 0 ..< size.y {
                for x in 0 ..< size.x {
                    if !leaves({x, y, z}, size, shift) { continue }
                    index: int = sampleIndex(size, x, y, z)
                    unload(user, x, y, z, field[index], materials[index] if materials != nil else 0)
                }
            }
        }
    }
    // move the content: a sample reads from `shift` ahead, so the walk goes up along an axis that shifts up and down along one that shifts down, and never overwrites what is
    // still to be read
    begin: Vec3i
    end: Vec3i
    step: Vec3i
    for axis in 0 ..< 3 {
        if shift[axis] >= 0 {
            begin[axis], end[axis], step[axis] = 0, size[axis], 1
        } else {
            begin[axis], end[axis], step[axis] = size[axis] - 1, -1, -1
        }
    }
    for z := begin.z; z != end.z; z += step.z {
        for y := begin.y; y != end.y; y += step.y {
            for x := begin.x; x != end.x; x += step.x {
                source: Vec3i = {x, y, z} + shift
                if source.x < 0 || source.y < 0 || source.z < 0 || source.x >= size.x || source.y >= size.y || source.z >= size.z { continue }
                to: int = sampleIndex(size, x, y, z)
                from: int = sampleIndex(size, source.x, source.y, source.z)
                field[to] = field[from]
                if materials != nil { materials[to] = materials[from] }
            }
        }
    }
    for z in 0 ..< size.z {
        for y in 0 ..< size.y {
            for x in 0 ..< size.x {
                source: Vec3i = {x, y, z} + shift
                if source.x >= 0 && source.y >= 0 && source.z >= 0 && source.x < size.x && source.y < size.y && source.z < size.z { continue }
                index: int = sampleIndex(size, x, y, z)
                value: f32
                material: u8
                if load != nil { value, material = load(user, x, y, z) }
                field[index] = value
                if materials != nil { materials[index] = material }
            }
        }
    }
}
