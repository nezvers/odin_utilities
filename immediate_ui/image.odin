package ui

// A picture of the program's own: a preview of a file, a logo, a banner.
//
//     preview := ui.Image{texture = ui_raylib.TextureRegister(texture), size = {640, 360}, name = "Preview of the mix"}
//     ui.UiImage(&ctx, preview, {240, 240})            // 240 x 135: as big as fits, in its own shape
//
// Corners: square, unless it says `corners = .THEME` (as round as the controls), `.ROUND` (a circle when it is as wide as high: the face of a person) or `.RADIUS` with a `radius`. The dialogs give
// theirs the corners of the theme by themselves (widgets/picker/dialogs.odin).
//
// `texture` is a number the glue understands: `TextureRegister` of the raylib and Karl2D glue gives one, in the kit it is the `kit.Texture`. The texture stays the program's and has to live until
// the frame is drawn.
//
// Limits: it is never shown bigger than `size` (give a bigger size for that); a picture that is shown much smaller than its texture is smoothed only when the texture was made for it
//     (`TextureSmooth` of the glue, image_smooth.odin); the four corners are alike; no border; not interactive; a painter without `draw_texture` shows an empty box.

ImageCorners :: enum u8 {
    AUTO,               // square, or what the window it is shown in makes of it (a preview in a dialog is as round as the controls)
    SQUARE,
    THEME,              // as round as the controls of the theme
    RADIUS,             // `radius`
    ROUND,              // as round as possible: a circle, or a pill when it is not as wide as high
}

Image :: struct {
    texture: u32,       // a handle of the glue (0: there is no picture, nothing is declared)
    size: Vec2,         // how big it is, which is also its shape (zero: the size of `source`)
    source: Rect,       // the part of the texture in pixels (zero size: all of it)
    name: string,       // what it shows, for a person who does not see it (accessibility.odin)
    corners: ImageCorners,
    radius: f32,        // for .RADIUS: logical units, at most a half of the shorter side
}

// The size a picture is shown in: its own, made smaller in its own shape when it does not fit `most` (an axis at 0 has no limit). Whole pixels, so its edges are sharp.
ImageSize :: proc(image: Image, most: Vec2 = {}) -> Vec2 {
    size: Vec2 = image.size
    if size.x <= 0 || size.y <= 0 { size = {image.source.z, image.source.w} }
    if size.x <= 0 || size.y <= 0 { return {} }
    scale: f32 = 1
    if most.x > 0 { scale = min(scale, most.x / size.x) }
    if most.y > 0 { scale = min(scale, most.y / size.y) }
    return {max(f32(int(size.x * scale + 0.5)), 1), max(f32(int(size.y * scale + 0.5)), 1)}
}

// Draws a picture, not bigger than `most`. Without a texture or a size there is nothing, also no gap: a program can pass a picture that is not loaded yet.
UiImage :: proc(ctx: ^Context, image: Image, most: Vec2 = {}) {
    size: Vec2 = ImageSize(image, most)
    if image.texture == 0 || size.x <= 0 { return }
    ElementOpen(ctx, {
        layout = {size = {Fixed(size.x), Fixed(size.y)}},
        draw = {kind = .IMAGE, name = image.name, texture = image.texture, source = image.source, cursor = int(image.corners), actual = image.radius},
    })
    ElementClose(ctx)
}
