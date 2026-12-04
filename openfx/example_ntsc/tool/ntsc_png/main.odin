// The NTSC effect without a host: `odin run openfx/example_ntsc/tool/ntsc_png -o:speed -- input.png output.png [frames [seed]]`.
// One frame writes output.png; several frames write output_0001.png, output_0002.png ... (the noise follows the frame number, so a still picture becomes a moving one).
// It shows that the effect core (`EffectRun`) has no OpenFX in it: any front end feeds it rows of float RGBA and takes rows back.
package main

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "base:runtime"
import "core:strconv"
import "core:strings"
import ntsc "../.."

main :: proc() {
    if len(os.args) < 3 {
        fmt.eprintln("usage: ntsc_png input.png output.png [frames [seed]]")
        os.exit(2)
    }
    frames, seed: int = 1, 0
    if len(os.args) > 3 { frames, _ = strconv.parse_int(os.args[3]) }
    if len(os.args) > 4 { seed, _ = strconv.parse_int(os.args[4]) }
    frames = max(frames, 1)

    picture, err := png.load_from_file(os.args[1], {.alpha_add_if_missing})
    if err != nil || picture == nil {
        fmt.eprintfln("cannot read %s (%v)", os.args[1], err)
        os.exit(1)
    }
    defer image.destroy(picture)
    width, height: int = picture.width, picture.height
    if picture.depth != 8 || picture.channels != 4 {
        fmt.eprintln("only 8 bit pictures are read")
        os.exit(1)
    }

    // everything is allocated here once; a frame allocates nothing
    storage: []f32 = make([]f32, ntsc.WorkspaceFloats(width, height))
    defer delete(storage)
    workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage, width, height)
    rgba: []f32 = make([]f32, width * 4)
    defer delete(rgba)
    result: [][4]u8 = make([][4]u8, width * height)
    defer delete(result)

    settings: ntsc.Settings = ntsc.SettingsDefault()
    settings.random_seed = i32(seed)
    for frame in 0 ..< frames {
        field: ntsc.Field = ntsc.FieldOf(settings.use_field, frame)
        for y in 0 ..< height {
            for i in 0 ..< width * 4 { rgba[i] = f32(picture.pixels[y * width * 4 + i]) / 255 }
            ntsc.FieldLoadRow(&workspace, field, y, rgba)
        }
        ntsc.EffectRun(&workspace, &settings, field, frame, {1, 1})
        for y in 0 ..< height {
            ntsc.FieldStoreRow(&workspace, y, rgba)
            for i in 0 ..< width * 4 { result[y * width + i / 4][i % 4] = u8(clamp(rgba[i] * 255 + 0.5, 0, 255)) }
        }
        path: string = os.args[2]
        if frames > 1 { path = fmt.tprintf("%s_%04d.png", strings.trim_suffix(os.args[2], ".png"), frame + 1) }
        // the standard helper that wraps pixels in an Image does not compile in this Odin version: the Image is made by hand and borrows the buffer
        out: image.Image = {width = width, height = height, channels = 4, depth = 8}
        out.pixels = transmute([dynamic]u8)runtime.Raw_Dynamic_Array{data = raw_data(result), len = len(result) * 4, cap = len(result) * 4, allocator = runtime.nil_allocator()}
        if png.save_to_file(path, &out) != nil {
            fmt.eprintfln("cannot write %s", path)
            os.exit(1)
        }
        fmt.println("wrote", path)
    }
}
