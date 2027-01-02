// Runtime rectangle packing for baking sprites, tiles and fonts into one texture.
// All memory comes from the allocator given to Init, so an arena (core:mem Arena over a pre-allocated buffer)
// per scene works well: pack, bake, then free everything at once.
package atlas_packer

import "core:fmt"
import "core:slice"
import stbrp "vendor:stb/rect_pack"
stb_Rect:: stbrp.Rect

rectf :: [4]f32
vec2i :: [2]int

AtlasPacker :: struct {
    ctx: stbrp.Context,
    buffer: []rectf,            // accumulate rects to pack
    stb_buffer: []stb_Rect,     // used for actual packing
    nodes: []stbrp.Node,        // as many nodes as atlas width
    length: int,                // used buffer
    atlas_size: i32,            // width == height
}

// Allocates buffers from `allocator`, nothing is freed by the packer. Use an arena or delete slices yourself.
// rect_capacity - how many rectangles can be requested through GetRects
Init :: proc(
    packer: ^AtlasPacker,
    atlas_size: i32,
    rect_capacity: int,
    allocator := context.allocator,
)->(ok:bool) {
    assert(atlas_size > 0)
    assert(rect_capacity > 0)

    packer^ = {}
    buffer, buffer_err: = make([]rectf, rect_capacity, allocator)
    stb_buffer, stb_err: = make([]stb_Rect, rect_capacity, allocator)
    nodes, nodes_err: = make([]stbrp.Node, atlas_size, allocator)
    if buffer_err != nil || stb_err != nil || nodes_err != nil {
        return false
    }

    packer.buffer = buffer
    packer.stb_buffer = stb_buffer
    packer.nodes = nodes
    packer.atlas_size = atlas_size
    Reset(packer)
    return true
}

// Forget all rectangles and start packing from scratch in the same memory
Reset :: proc(packer: ^AtlasPacker) {
    packer.length = 0
    stbrp.init_target(&packer.ctx, packer.atlas_size, packer.atlas_size, raw_data(packer.nodes), cast(i32)len(packer.nodes))
}

// Returns slice of `count` rectangles to fill with sizes (zw). After Pack the slice holds positions (xy)
GetRects :: proc(packer: ^AtlasPacker, count: int)->(result:[]rectf, ok:bool) {
    if packer.length + count > len(packer.buffer) {
        // TODO: maybe support partial return. Or have itteratable function one by one
        return
    }
    result = packer.buffer[packer.length:packer.length+count]
    packer.length += count
    ok = true
    return
}

CopySizes :: proc(original_rects: []rectf, packed_rects: []rectf) {
    assert(len(original_rects) <= len(packed_rects))

    for i:int = 0; i < len(original_rects); i += 1 {
        packed_rects[i].zw = original_rects[i].zw
    }
}

Pack :: proc(packer: ^AtlasPacker)->(ok:bool) {
    for i:int = 0; i < packer.length; i += 1 {
        rect: ^rectf = &packer.buffer[i]
        packer.stb_buffer[i] = {
            id = cast(i32)i,
            w = stbrp.Coord(rect.z),
            h = stbrp.Coord(rect.w),
        }
    }

    // Packing
    rect_pack_res := stbrp.pack_rects(&packer.ctx, raw_data(packer.stb_buffer[:packer.length]), i32(packer.length))
    if rect_pack_res != 1 {
        fmt.printf("Failed packing \n")
        // TODO: add support for overflowing into multiple textures
        return false
    }

    // TODO: multi-texture support - check rect.was_packed
    readPositions(packer)
    return true
}

// Gives every requested rectangle its place. stb sorts with the qsort of the C library, which leaves rectangles of the same size in any order: the same
// sprites stood elsewhere in the atlas on every system. The places of one size are interchangeable, so they are dealt out in the order of the requests.
@(private)
readPositions :: proc(packer: ^AtlasPacker) {
    packed: []stb_Rect = packer.stb_buffer[:packer.length]
    slice.sort_by(packed, proc(a: stb_Rect, b: stb_Rect) -> bool {
        if a.h != b.h { return a.h < b.h }
        if a.w != b.w { return a.w < b.w }
        if a.y != b.y { return a.y < b.y }
        return a.x < b.x
    })
    // the id is not needed any more: the first rectangle of a size counts there how many of its places are taken
    for &rect in packed { rect.id = 0 }
    for &rect in packer.buffer[:packer.length] {
        width, height: stbrp.Coord = stbrp.Coord(rect.z), stbrp.Coord(rect.w)
        first, end: int = 0, len(packed)
        for first < end {
            middle: int = (first + end) / 2
            if packed[middle].h < height || (packed[middle].h == height && packed[middle].w < width) { first = middle + 1 } else { end = middle }
        }
        place: stb_Rect = packed[first + int(packed[first].id)]
        packed[first].id += 1
        rect.xy = {f32(place.x), f32(place.y)}
    }
}
