#+build js
package box3d_shared

import "core:strings"

// The browser has no file system: the sample data is embedded into the program (about 1.1 MB) and found by the end of the path
// ("meshes/stairs.obj"), so the callers of the native build keep their path logic.
@(private = "file")
EmbeddedFile :: struct {
    name: string,
    data: string,
}

@(private = "file")
EMBEDDED_FILES := [?]EmbeddedFile{
    {"hulls/axe.txt", #load("../data/hulls/axe.txt")},
    {"meshes/building.obj", #load("../data/meshes/building.obj")},
    {"meshes/collision_mesh_01.obj", #load("../data/meshes/collision_mesh_01.obj")},
    {"meshes/conveyor.obj", #load("../data/meshes/conveyor.obj")},
    {"meshes/single_triangle.obj", #load("../data/meshes/single_triangle.obj")},
    {"meshes/stairs.obj", #load("../data/meshes/stairs.obj")},
    {"meshes/test_map01.obj", #load("../data/meshes/test_map01.obj")},
    {"meshes/voxel_mesh_01.obj", #load("../data/meshes/voxel_mesh_01.obj")},
    {"meshes/voxel_mesh_02.obj", #load("../data/meshes/voxel_mesh_02.obj")},
    {"meshes/voxel_mesh_03.obj", #load("../data/meshes/voxel_mesh_03.obj")},
    {"meshes/voxel_mesh_04.obj", #load("../data/meshes/voxel_mesh_04.obj")},
    {"trees/bounds01.txt", #load("../data/trees/bounds01.txt")},
    {"trees/bounds02.txt", #load("../data/trees/bounds02.txt")},
    {"trees/bounds03.txt", #load("../data/trees/bounds03.txt")},
}

// Same contract as the native one: a copy owned by the caller's allocator.
ReadDataFile :: proc(path: string, allocator := context.allocator) -> (data: []u8, ok: bool) {
    for file in EMBEDDED_FILES {
        if strings.has_suffix(path, file.name) {
            copy_data: []u8 = make([]u8, len(file.data), allocator)
            copy(copy_data, transmute([]u8)file.data)
            return copy_data, true
        }
    }
    return nil, false
}
