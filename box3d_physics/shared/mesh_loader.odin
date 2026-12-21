// Port of box3d/samples/mesh_loader.cpp/.h (wavefront obj into Box3D mesh data) and of the LoadHullPoints
// helper of sample_issues.cpp (data/hulls/axe.txt). The files come through ReadDataFile (embedded in the web build).
// The tree files (data/trees) are read by the tree sample itself in C++, they are not part of mesh_loader.
package box3d_shared

import b3 "../box3d"
import "core:fmt"
import "core:strconv"
import "core:strings"

// Folder of the sample data (box3d_physics/data), made from this file's location.
DATA_DIR :: #directory + "../data/"

// Unbounded input size, so the arrays are dynamic: the caller picks the allocator and frees with DestroyTempMesh.
TempMesh :: struct {
    vertices:        [dynamic]b3.Vec3,
    indices:         [dynamic]i32,
    materialIndices: [dynamic]u8,
}

DestroyTempMesh :: proc(mesh: ^TempMesh) {
    delete(mesh.vertices)
    delete(mesh.indices)
    delete(mesh.materialIndices)
    mesh^ = {}
}

// Resolves an obj file name inside data/meshes into buf (e.g. "stairs.obj").
MeshPath :: proc(name: string, buf: []u8) -> string {
    return fmt.bprintf(buf, "%smeshes/%s", DATA_DIR, name)
}

// Resolves a hull point file name inside data/hulls into buf (e.g. "axe.txt").
HullPath :: proc(name: string, buf: []u8) -> string {
    return fmt.bprintf(buf, "%shulls/%s", DATA_DIR, name)
}

// Load a wavefront obj file. Polygons are triangulated as a fan (tinyobj with earcut in C++: the
// same for convex faces). A missing obj is refused rather than fatal, like the C++.
LoadTempMesh :: proc(path: string, tempMesh: ^TempMesh, scale: f32, zUp: bool, allocator := context.allocator) -> bool {
    clear(&tempMesh.vertices)
    clear(&tempMesh.indices)
    clear(&tempMesh.materialIndices)
    tempMesh.vertices.allocator = allocator
    tempMesh.indices.allocator = allocator
    tempMesh.materialIndices.allocator = allocator

    data, read_ok := ReadDataFile(path, context.temp_allocator)
    if !read_ok {
        fmt.eprintfln("Failed to load mesh '%s'", path)
        return false
    }
    defer delete(data, context.temp_allocator)

    text: string = string(data)
    materialIndex: u8 = 0
    face: [dynamic]i32
    face.allocator = context.temp_allocator
    defer delete(face)

    for line in strings.split_lines_iterator(&text) {
        fields: []string = strings.fields(line, context.temp_allocator)
        defer delete(fields, context.temp_allocator)
        if len(fields) == 0 {
            continue
        }
        switch fields[0] {
        case "v":
            if len(fields) < 4 {
                continue
            }
            x: f32 = scale * f32(strconv.parse_f64(fields[1]) or_else 0)
            y: f32 = scale * f32(strconv.parse_f64(fields[2]) or_else 0)
            z: f32 = scale * f32(strconv.parse_f64(fields[3]) or_else 0)
            append(&tempMesh.vertices, zUp ? b3.Vec3{y, z, x} : b3.Vec3{x, y, z})
        case "f":
            clear(&face)
            for token in fields[1:] {
                // "v", "v/vt", "v//vn" or "v/vt/vn"; negative indices count from the end.
                slash: int = strings.index_byte(token, '/')
                vertexToken: string = slash < 0 ? token : token[:slash]
                index: int = strconv.parse_int(vertexToken) or_else 0
                if index < 0 {
                    index = len(tempMesh.vertices) + index
                } else {
                    index -= 1
                }
                append(&face, i32(index))
            }
            for k in 1 ..< len(face) - 1 {
                append(&tempMesh.indices, face[0], face[k], face[k + 1])
                append(&tempMesh.materialIndices, materialIndex)
                materialIndex = (materialIndex + 1) % 3
            }
        }
    }
    return true
}

// Returns nil if the mesh cannot be created. The caller frees with DestroyMeshData.
CreateMeshData :: proc(path: string, scale: f32, zUp: bool, useMedianSplit: bool, identifyConvexEdges: bool,
                       weldVertices: bool) -> ^b3.MeshData {
    mesh: TempMesh
    defer DestroyTempMesh(&mesh)
    if !LoadTempMesh(path, &mesh, scale, zUp) {
        return nil
    }

    if len(mesh.indices) < 3 || len(mesh.vertices) < 3 {
        fmt.eprintfln("Mesh '%s' has no usable triangles", path)
        return nil
    }

    def: b3.MeshDef
    def.vertices = raw_data(mesh.vertices)
    def.vertexCount = i32(len(mesh.vertices))
    def.indices = raw_data(mesh.indices)
    def.triangleCount = i32(len(mesh.indices) / 3)
    def.materialIndices = raw_data(mesh.materialIndices)
    def.useMedianSplit = useMedianSplit
    def.identifyEdges = identifyConvexEdges
    def.weldVertices = weldVertices
    def.weldTolerance = 0.002

    meshData: ^b3.MeshData = b3.CreateMesh(def, nil, 0)
    if meshData == nil {
        fmt.eprintfln("Mesh '%s' has no usable triangles", path)
    }
    return meshData
}

// Null tolerant.
DestroyMeshData :: proc(meshData: ^b3.MeshData) {
    if meshData != nil {
        b3.DestroyMesh(meshData)
    }
}

// Port of LoadHullPoints (sample_issues.cpp): reads the numbers of the first `= { ... }` initializer if the file
// has one, else all numbers, three per point. Returns true when at least one point was read.
LoadHullPoints :: proc(path: string, points: ^[dynamic]b3.Vec3) -> bool {
    clear(points)
    data, read_ok := ReadDataFile(path, context.temp_allocator)
    if !read_ok {
        fmt.eprintfln("Failed to open '%s'", path)
        return false
    }
    defer delete(data, context.temp_allocator)

    begin: int = 0
    end: int = len(data)
    for c in 0 ..< len(data) {
        if data[c] != '{' {
            continue
        }
        prev: int = c - 1
        for prev >= 0 && (data[prev] == ' ' || data[prev] == '\t' || data[prev] == '\r' || data[prev] == '\n') {
            prev -= 1
        }
        if prev < 0 || data[prev] != '=' {
            continue
        }
        begin = c + 1
        depth: int = 1
        end = begin
        for ; end < len(data); end += 1 {
            if data[end] == '{' {
                depth += 1
            } else if data[end] == '}' {
                depth -= 1
                if depth == 0 {
                    break
                }
            }
        }
        break
    }

    values: [dynamic]f32
    values.allocator = context.temp_allocator
    defer delete(values)
    text: string = string(data[begin:end])
    cursor: int = 0
    for cursor < len(text) {
        // Take the longest run that parses as a number, else skip one character (strtof behaviour).
        stop: int = cursor
        for stop < len(text) && strings.contains_rune("+-.0123456789eE", rune(text[stop])) {
            stop += 1
        }
        value, ok := strconv.parse_f32(text[cursor:stop])
        if stop == cursor || !ok {
            cursor += 1
            continue
        }
        append(&values, value)
        cursor = stop
    }

    if len(values) % 3 != 0 {
        fmt.eprintfln("'%s' has %d values, not a multiple of 3", path, len(values))
    }
    count: int = len(values) / 3
    for i in 0 ..< count {
        append(points, b3.Vec3{values[3 * i], values[3 * i + 1], values[3 * i + 2]})
    }
    return count > 0
}
