package box3d_odin

// Pointer taking wrapper for the compound query of the compound samples (the vendor proc is `#by_ptr`, see compat.odin)

import b3 "vendor:box3d"

QueryCompoundPtr :: proc "contextless" (compound: ^b3.CompoundData, aabb: b3.AABB, fcn: proc "c" (compound: ^b3.CompoundData, childIndex: i32, ctx: rawptr) -> bool, ctx: rawptr) {
    f := cast(proc "c" (^b3.CompoundData, b3.AABB, proc "c" (^b3.CompoundData, i32, rawptr) -> bool, rawptr))b3.QueryCompound
    f(compound, aabb, fcn, ctx)
}

CompoundTreeHeight :: proc(compound: ^b3.CompoundData) -> i32 {
    if compound.tree.nodes == nil || compound.tree.nodeCount == 0 {
        return 0
    }
    return i32(compound.tree.nodes[compound.tree.root].height)
}
