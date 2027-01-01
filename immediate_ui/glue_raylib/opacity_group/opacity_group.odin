package opacity_group

// A group of raylib drawing that fades as one picture (`opacity` of CSS), for the glue of the ui and the one of the demo kit. What is on the screen is copied before the group, the group is drawn as if it
// did not fade, and the copy is drawn over it again with what is missing of the opacity: the same colors as a picture that is blended by itself, without a render texture (which would need a right
// alpha channel, and takes the multisampling and the clip of the window away). Groups nest.

import "core:c"
import "core:math"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

// raylib does not hand out the copy of the OpenGL it links to
when ODIN_OS == .Windows {
    foreign import opengl "system:opengl32.lib"
} else when ODIN_OS == .Darwin {
    foreign import opengl "system:OpenGL.framework"
} else {
    foreign import opengl "system:GL"
}

@(default_calling_convention = "system")
foreign opengl {
    glBindTexture :: proc(target: c.uint, texture: c.uint) ---
    glCopyTexSubImage2D :: proc(target: c.uint, level: c.int, x_offset: c.int, y_offset: c.int, x: c.int, y: c.int, width: c.int, height: c.int) ---
    glGetIntegerv :: proc(name: c.uint, values: [^]c.int) ---
}

@(private)
TEXTURE_2D :: 0x0DE1
@(private)
VIEWPORT :: 0x0BA2

MAX_GROUPS :: 8

@(private)
Group :: struct {
    texture: rl.Texture2D,          // stays for the next group at the same depth
    rect: rl.Rectangle,             // in pixels of what is drawn into, from the top
    viewport: [2]i32,
}

@(private)
groups: [MAX_GROUPS]Group
@(private)
group_count: int

// `rect` holds all that is drawn until End, in the coordinates of the drawing (a camera and the scale of the display count). False when there is no room for a group: then End is not called.
Begin :: proc(rect: rl.Rectangle) -> bool {
    if group_count >= MAX_GROUPS { return false }
    rlgl.DrawRenderBatchActive()
    group: ^Group = &groups[group_count]
    // the size of the target that is bound: of the window or of a render texture
    viewport: [4]c.int
    glGetIntegerv(VIEWPORT, raw_data(viewport[:]))
    group.viewport = {viewport[2], viewport[3]}
    view: rl.Matrix = rlgl.GetMatrixModelview()
    low, high: [2]f32 = max(f32), min(f32)
    for corner in ([4][2]f32{{rect.x, rect.y}, {rect.x + rect.width, rect.y}, {rect.x, rect.y + rect.height}, {rect.x + rect.width, rect.y + rect.height}}) {
        point: [4]f32 = view * [4]f32{corner.x, corner.y, 0, 1}
        for i in 0 ..< 2 { low[i], high[i] = min(low[i], point[i]), max(high[i], point[i]) }
    }
    left: i32 = clamp(i32(math.floor(low.x)), 0, viewport[2])
    top: i32 = clamp(i32(math.floor(low.y)), 0, viewport[3])
    width: i32 = clamp(i32(math.ceil(high.x)), left, viewport[2]) - left
    height: i32 = clamp(i32(math.ceil(high.y)), top, viewport[3]) - top
    group.rect = {f32(left), f32(top), f32(width), f32(height)}
    if width > 0 && height > 0 {
        if group.texture.width < width || group.texture.height < height {
            size: [2]i32 = {max(group.texture.width, (width + 127) / 128 * 128), max(group.texture.height, (height + 127) / 128 * 128)}
            if group.texture.id != 0 { rl.UnloadTexture(group.texture) }
            // without alpha: what the window has there is not how much of its color counts
            group.texture = {width = size.x, height = size.y, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8}
            group.texture.id = rlgl.LoadTexture(nil, size.x, size.y, c.int(rl.PixelFormat.UNCOMPRESSED_R8G8B8), 1)
            if group.texture.id == 0 {
                group.texture = {}
                return false
            }
        }
        glBindTexture(TEXTURE_2D, group.texture.id)
        glCopyTexSubImage2D(TEXTURE_2D, 0, 0, 0, left, viewport[3] - top - height, width, height)
        glBindTexture(TEXTURE_2D, 0)
    }
    group_count += 1
    return true
}

End :: proc(opacity: f32) {
    if group_count == 0 { return }
    group_count -= 1
    group: ^Group = &groups[group_count]
    if group.rect.width <= 0 || group.rect.height <= 0 { return }
    // pixel for pixel, whatever camera is on
    rlgl.DrawRenderBatchActive()
    view, projection: rl.Matrix = rlgl.GetMatrixModelview(), rlgl.GetMatrixProjection()
    rlgl.SetMatrixModelview(rl.Matrix(1))
    rlgl.SetMatrixProjection(rl.MatrixOrtho(0, f32(group.viewport.x), f32(group.viewport.y), 0, 0, 1))
    // (the rows of the copy count from the bottom)
    rl.DrawTextureRec(group.texture, {0, 0, group.rect.width, -group.rect.height}, {group.rect.x, group.rect.y}, {255, 255, 255, u8(clamp(1 - opacity, 0, 1) * 255 + 0.5)})
    rlgl.DrawRenderBatchActive()
    rlgl.SetMatrixModelview(view)
    rlgl.SetMatrixProjection(projection)
}

// Gives the textures back: before the window closes, when a program cares
Unload :: proc() {
    for &group in groups {
        if group.texture.id != 0 { rl.UnloadTexture(group.texture) }
        group = {}
    }
}
