package box3d_odin

// Pointer taking wrapper for the mesh height of the mesh samples (the vendor proc is `#by_ptr`, see compat.odin)

import b3 "vendor:box3d"

GetMeshHeight :: proc "contextless" (mesh: ^b3.MeshData) -> i32 {
    f := cast(proc "c" (^b3.MeshData) -> i32)b3.GetHeight
    return f(mesh)
}
