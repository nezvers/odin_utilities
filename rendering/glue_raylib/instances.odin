package render_raylib

// Instanced drawing on raylib: a small shape (corners, optional 16 bit indices) drawn once per instance of a buffer of rows. An instance is `rows`
// vec4 attributes with divisor 1 at locations `first_row` and up (the corners are attribute 0), so a shader reads its instance as plain inputs. One
// buffer may feed several shapes (box3d_physics draws cubes and triangles from one), and a draw may start at any slot: GL ES and WebGL have no base
// instance, so the rows of the shape are pointed at the first slot for that draw and back at 0 after it (no attribute then reaches past the buffer).
// The buffer is made once at its capacity and updated in place (`InstanceBufferUpdate` of a run of slots): nothing is made or freed per frame, unlike
// raylib's `DrawMeshInstanced`, which loads and unloads a buffer of matrices on every call.
//
//     buffer: InstanceBuffer
//     InstanceBufferLoad(&buffer, capacity, size_of(MyInstance), 6)
//     quad: InstanceShape
//     InstanceShapeLoad(&quad, &buffer, corners[:], 2, indices[:])
//     InstanceBufferUpdate(&buffer, raw_data(instances), 0, len(instances))
//     rlgl.EnableShader(...) ; InstanceShapeDraw(&quad, 0, len(instances))

import "vendor:raylib/rlgl"

// One attribute of an interleaved vertex: at shader `location`, `components` of `type` (rlgl.FLOAT, or rlgl.UNSIGNED_BYTE with `normalized`)
// starting `offset` bytes into the vertex
VertexAttribute :: struct {
    location:   u32,
    components: int,
    type:       i32,
    normalized: bool,
    offset:     int,
}

// The rows of the instances on the GPU: `capacity` slots of `stride` bytes, of which the shapes read `rows` vec4 from the start of a slot
InstanceBuffer :: struct {
    buffer:   u32,
    capacity: int,
    stride:   int,
    rows:     int,
}

// A shape and the vertex array that joins it with an instance buffer
InstanceShape :: struct {
    vao:        u32,
    corners:    u32,
    indices:    u32,
    vertices:   int,           // corners drawn when there are no indices
    elements:   int,           // indices drawn, 0 for none
    first_row:  u32,           // the attribute location of row 0
    // the instance buffer it reads (copied, so the owner of both may move)
    buffer:     u32,
    capacity:   int,
    stride:     int,
    rows:       int,
}

// Makes the buffer, zeros or `data` (capacity * stride bytes). False when GL gave no buffer.
InstanceBufferLoad :: proc(b: ^InstanceBuffer, capacity, stride, rows: int, data: rawptr = nil) -> bool {
    assert(capacity > 0 && rows > 0 && stride >= rows * 16)
    b^ = {capacity = capacity, stride = stride, rows = rows}
    b.buffer = rlgl.LoadVertexBuffer(data, i32(capacity * stride), true)
    return b.buffer != 0
}

// Copies `count` slots from `data` into the buffer at slot `first`
InstanceBufferUpdate :: proc(b: ^InstanceBuffer, data: rawptr, first, count: int) {
    assert(first >= 0 && first + count <= b.capacity)
    if count > 0 { rlgl.UpdateVertexBuffer(b.buffer, data, i32(count * b.stride), i32(first * b.stride)) }
}

InstanceBufferUnload :: proc(b: ^InstanceBuffer) {
    if b.buffer != 0 { rlgl.UnloadVertexBuffer(b.buffer) }
    b^ = {}
}

// Makes the shape's vertex array: `corners` as attribute 0 with `components` floats a corner, `indices` (u16, may be empty) and the rows of `b`
// at `first_row`.. with divisor 1, reading from slot 0.
InstanceShapeLoad :: proc(s: ^InstanceShape, b: ^InstanceBuffer, corners: []f32, components: int, indices: []u16 = nil, first_row: u32 = 1) -> bool {
    assert(len(corners) % components == 0)
    attributes: [1]VertexAttribute = {{location = 0, components = components, type = rlgl.FLOAT}}
    return InstanceShapeLoadVertices(s, b, raw_data(corners), len(corners) / components, components * size_of(f32), attributes[:], indices, first_row)
}

// The same with interleaved vertices of several attributes (position, normal, uv, colour of a mesh): `count` vertices of `stride` bytes at
// `vertices`. The locations of `attributes` and the `b.rows` locations from `first_row` must not meet (raylib binds its vertex names at 0 to 5;
// take `first_row` from GetShaderLocationAttrib of the instance input).
InstanceShapeLoadVertices :: proc(s: ^InstanceShape, b: ^InstanceBuffer, vertices: rawptr, count, stride: int, attributes: []VertexAttribute, indices: []u16 = nil, first_row: u32 = 1) -> bool {
    assert(count > 0 && b.buffer != 0)
    s^ = {vertices = count, elements = len(indices), first_row = first_row}
    s.vao = rlgl.LoadVertexArray()
    if s.vao == 0 { return false }
    rlgl.EnableVertexArray(s.vao)
    s.corners = rlgl.LoadVertexBuffer(vertices, i32(count * stride), false)
    // bound while the vertex array is, so it belongs to it
    if len(indices) > 0 { s.indices = rlgl.LoadVertexBufferElement(raw_data(indices), i32(len(indices) * size_of(u16)), false) }
    for a in attributes {
        rlgl.SetVertexAttribute(a.location, i32(a.components), a.type, a.normalized, i32(stride), i32(a.offset))
        rlgl.EnableVertexAttribute(a.location)
    }
    rlgl.DisableVertexArray()
    InstanceShapeAttach(s, b)
    return true
}

// Makes the shape read the rows of `b` from now on (a bigger buffer made when a longer run of instances came; the old one may be unloaded after
// this). `b` has the row count of the buffer the shape was made with.
InstanceShapeAttach :: proc(s: ^InstanceShape, b: ^InstanceBuffer) {
    assert(b.buffer != 0 && (s.buffer == 0 || b.rows == s.rows))
    s.buffer, s.capacity, s.stride, s.rows = b.buffer, b.capacity, b.stride, b.rows
    rlgl.EnableVertexArray(s.vao)
    InstanceShapePoint(s, 0)
    for k in 0 ..< s.rows {
        rlgl.EnableVertexAttribute(s.first_row + u32(k))
        rlgl.SetVertexAttributeDivisor(s.first_row + u32(k), 1)
    }
    rlgl.DisableVertexArray()
}

// What raylib's DrawMesh gives a shader as `mvp` inside BeginMode3D (rlgl's transform, model view and projection), for `rlgl.SetUniformMatrix`
// before an instanced draw of a shader that places its instances itself
InstanceMvp :: proc() -> rlgl.Matrix {
    return rlgl.GetMatrixProjection() * rlgl.GetMatrixModelview() * rlgl.GetMatrixTransform()
}

// Points the rows of the shape at slot `first` of its buffer. The shape's vertex array must be bound (InstanceShapeDraw does it).
InstanceShapePoint :: proc(s: ^InstanceShape, first: int) {
    rlgl.EnableVertexBuffer(s.buffer)
    for k in 0 ..< s.rows {
        rlgl.SetVertexAttribute(s.first_row + u32(k), 4, rlgl.FLOAT, false, i32(s.stride), i32(first * s.stride + k * 16))
    }
}

// Draws `count` instances from slot `first` with the shader that is enabled (rlgl.EnableShader and its uniforms are the caller's)
InstanceShapeDraw :: proc(s: ^InstanceShape, first, count: int) {
    if count <= 0 { return }
    assert(first >= 0 && first + count <= s.capacity)
    rlgl.EnableVertexArray(s.vao)
    if first != 0 { InstanceShapePoint(s, first) }
    if s.elements > 0 {
        // nil: the indices come from the element buffer of the vertex array
        rlgl.DrawVertexArrayElementsInstanced(0, i32(s.elements), nil, i32(count))
    } else {
        rlgl.DrawVertexArrayInstanced(0, i32(s.vertices), i32(count))
    }
    if first != 0 { InstanceShapePoint(s, 0) }
    rlgl.DisableVertexArray()
}

InstanceShapeUnload :: proc(s: ^InstanceShape) {
    if s.vao != 0 { rlgl.UnloadVertexArray(s.vao) }
    if s.corners != 0 { rlgl.UnloadVertexBuffer(s.corners) }
    if s.indices != 0 { rlgl.UnloadVertexBuffer(s.indices) }
    s^ = {}
}
