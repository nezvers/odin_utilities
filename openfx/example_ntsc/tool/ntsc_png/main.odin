// The NTSC effect without a host, on a picture or an image sequence:
//   odin run openfx/example_ntsc/tool/ntsc_png -o:speed -- input output.png [options]      odin run ... -- --list
// A video as input (.mp4 .mov .mkv .webm .avi .m4v .gif) and a video file as output: the frames are cut and encoded with ffmpeg, which is downloaded once when it is not installed (video.odin).
// input is a PNG file, a folder of PNG files (frames in the order of their names) or a PNG strip cut into frames with --strip N.
// A single picture with --frames N repeats it (the noise follows the frame number, so a still becomes a moving picture).
// Keyframes, datamosh, added motion and lost blocks that show the last picture need frames to replay: give a folder or a strip (a single picture has no motion to carry),
// the frame rate for a keyframe interval in seconds is --fps (default 24).
// The camera's Woven and Blended fields need the frame before: with a sequence and `--set use_field=3` (Both) each frame and the one before it go through the sensor and are woven.
// One frame writes output.png; several write output_0001.png, output_0002.png ...
//
// Options
//   --set name=value   a control of the effect (names, kinds and ranges: --list); a switch takes 0/1, on/off or true/false, a choice the number of its option
//   --frames N         how many frames to make from a single picture (default 1; a folder or a strip has as many frames as it holds)
//   --strip N          the input is a row of N frames of the same size
//   --scale-in S       resize every frame by S before the effect (tiny sprites need it: the filters work in pixels of a TV line)
//   --scale-out S      resize the result by S after the effect
//   --background RRGGBB   flatten transparency onto this colour (hex) before the effect and write opaque pictures. Without it the effect sees the picture on black
//                      and the alpha of the input is kept, so a sprite sheet stays a sprite sheet
//   --preset file.json   settings of a preset of ntsc-rs (or NTSCRT), applied where it stands among the options: a later --set wins
//   --save-preset file.json   write the final settings as a preset of ntsc-rs
//   --fps N            the rate of the frames, for a keyframe interval in seconds (default 24)
//   --threads N        threads for the effect (default: all cores; the picture is the same for any number)
//   --crf N            quality of the video encode, 0 best to 51 worst (default 18)
//   --keep-frames      keep the folders of frames of a video job (next to the output: <output>.frames and <output>.frames.out)
//   --resample nearest|linear   how both resizes sample (default nearest: hard pixels stay hard)
//
// It shows that the effect core (`EffectRun`) has no OpenFX in it: any front end feeds it rows of float RGBA and takes rows back.
package main

import "base:runtime"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import ntsc "../.."
import "../../../../ffmpeg_setup"

USAGE :: "usage: ntsc_png input output.png [--frames N] [--start FRAME] [--strip N] [--scale-in S] [--scale-out S] [--resample nearest|linear] [--background RRGGBB] [--fps N] [--crf N] [--keep-frames] [--threads N] [--preset file.json] [--save-preset file.json] [--set name=value]...   |   ntsc_png --list"

Options :: struct {
    start: int,                 // the number of the first frame: the noise and the places on the tape are those of this moment
    frames, strip, threads, fps: int,
    scale_in, scale_out: f64,
    linear: bool,
    save_preset: string,
    crf: int,
    keep_frames: bool,
    flatten: bool,
    background: [3]f32,
    values: ntsc.ControlValues,
    stream: Source,                 // set by the video route: the frames come from a decoder (see `Source.pipe`)
    sink: ^os.File,                 // set by the video route: the frames go to this pipe (an encoder) instead of PNG files
}

// Where the frames come from: files, or crops of one strip
Source :: struct {
    files: [dynamic]string,     // a folder: one file per frame
    strip: ^image.Image,        // a strip: one decoded picture
    count: int,
    width, height: int,         // of one frame
    pipe: ^os.File,             // a stream: raw RGBA frames from a decoder, kept in `ring` as far back as a replay reaches
    ring: [][][4]u8,
    next: int,                  // frames read from the pipe so far
}

main :: proc() {
    if len(os.args) == 2 && os.args[1] == "--list" {
        for info in ntsc.CONTROLS { fmt.printfln("%-34s %-8v default %v  range %v .. %v", info.name, info.kind, info.default, info.min, info.max) }
        return
    }
    if len(os.args) < 3 { fmt.eprintln(USAGE); os.exit(2) }
    options: Options = {frames = 1, threads = os.get_processor_core_count(), fps = 24, crf = 18, scale_in = 1, scale_out = 1, values = ntsc.ControlDefaults()}
    parseOptions(&options)
    if options.save_preset != "" {
        builder: strings.Builder
        strings.builder_init(&builder, context.temp_allocator)
        ntsc.PresetWrite(options.values, &builder)
        if err := os.write_entire_file(options.save_preset, transmute([]u8)strings.to_string(builder)); err != nil { fmt.eprintfln("cannot write %s", options.save_preset); os.exit(1) }
    }
    if ffmpeg_setup.IsVideoPath(os.args[1]) {
        RenderVideo(os.args[1], os.args[2], options, options.crf, options.keep_frames)
        return
    }
    Render(os.args[1], os.args[2], options)
}

// Every frame of the input through the effect, written next to `output`; returns how many files were written
// the threads of the effect stay for the whole run (a stage a frame used to make and join them)
pool: ntsc.Pool
render_lock: sync.Mutex         // one Render at a time: the pool is global (tests run in parallel threads)

Render :: proc(input, output: string, options: Options) -> (written: int) {
    sync.mutex_guard(&render_lock)
    ntsc.PoolInit(&pool, options.threads)
    defer ntsc.PoolDestroy(&pool)
    source: Source = options.stream if options.stream.pipe != nil else sourceOpen(input, options)
    frames: int = source.count if source.count > 1 else options.frames
    if source.pipe != nil { frames = max(int) }
    width, height: int = scaledSize(source.width, source.height, options.scale_in)
    out_width, out_height: int = scaledSize(width, height, options.scale_out)

    settings: ntsc.Settings = ntsc.SettingsFromValues(options.values)
    // everything is allocated here once; a frame allocates nothing but what the decoder of a file needs
    // keyframes: the errors of the decoder that persist (datamosh, added motion, lost blocks showing the last picture) are found again from the last keyframe it received, as the plug-in does
    comp: ntsc.Compression = settings.compression
    interval: int = ntsc.MoshInterval(comp.keyframes, f64(options.fps))
    mosh: bool = comp.enabled && interval > 0 && (comp.datamosh > 0 || (comp.motion != .NONE && comp.motion_speed != 0) || (comp.loss > 0 && comp.concealment == .LAST_PICTURE))
    // an interlaced camera puts the fields of a frame and the frame before together (after the sensor has read each); the frame before waits in the planes of the picture before
    camera: ntsc.Camera = settings.camera
    interlaced: bool = camera.enabled && (camera.fields == .WOVEN || camera.fields == .BLENDED) && settings.use_field == .BOTH
    // the camera and the codec of NTSCRT work on a smaller picture, the capture (capture.odin): a second workspace of that size holds them, the one of the picture the rest
    capture: ntsc.CaptureSpec = ntsc.CaptureSpecMake(&settings, width, height)
    // the two fields of the interleaved kinds are worked one after the other: only a look without the NTSC signal (where the fields make no difference) takes the capture then
    interleaved: bool = settings.use_field == .INTERLEAVED_UPPER || settings.use_field == .INTERLEAVED_LOWER
    if interlaced || (interleaved && settings.signal) { capture.wanted = false }
    storage: []f32 = make([]f32, ntsc.WorkspaceFloats(width, height, interlaced, mosh && !capture.wanted, ntsc.AliasWanted(settings.resolution) && !capture.wanted))
    defer delete(storage)
    workspace: ntsc.Workspace = ntsc.WorkspaceMake(storage, width, height, ntsc.AliasWanted(settings.resolution) && !capture.wanted)
    small_storage: []f32
    small: ntsc.Workspace
    if capture.wanted {
        small_storage = make([]f32, ntsc.WorkspaceFloats(capture.width, capture.height, mosh, mosh))
        small = ntsc.WorkspaceMake(small_storage, capture.width, capture.height)
    }
    defer delete(small_storage)
    spare: [3][]f32 = workspace.previous
    if !mosh && interlaced { workspace.previous = {} }
    replay: MoshFrames
    replay.capture = capture
    if mosh || interlaced {
        replay.tmp_storage = make([]f32, 4 * width * height)
        replay.tmp = ntsc.WorkspaceMake(replay.tmp_storage, width, height)
        replay.pixels, replay.scaled = make([][4]u8, source.width * source.height), make([][4]u8, width * height)
        replay.rgba = make([]f32, width * 4)
        replay.source, replay.options, replay.width, replay.height = &source, options, width, height
    }
    defer if mosh || interlaced { delete(replay.tmp_storage); delete(replay.pixels); delete(replay.scaled); delete(replay.rgba) }
    rgba: []f32 = make([]f32, width * 4)
    defer delete(rgba)
    frame_pixels: [][4]u8 = make([][4]u8, source.width * source.height)
    defer delete(frame_pixels)
    scaled: [][4]u8 = make([][4]u8, width * height)
    defer delete(scaled)
    alphas: []u8 = make([]u8, width * height)
    defer delete(alphas)
    final: [][4]u8 = make([][4]u8, out_width * out_height)
    defer delete(final)

    // the replay of a frame builds on the one before (two steps instead of every step since the keyframe): the cache refers to the buffers in the order they were made, so every frame starts from the same planes
    base_full, base_small: ntsc.MoshPlanes = workspace.mosh, small.mosh
    cache_full, cache_small: ntsc.MoshCache
    for frame in 0 ..< frames {
        if source.pipe != nil && !streamAdvance(&source, frame) { break }
        sourceFrame(&source, frame, frame_pixels)
        resize(frame_pixels, source.width, source.height, scaled, width, height, options.linear)
        for pixel, i in scaled { alphas[i] = pixel.a }
        compose(scaled, options)
        moment: int = options.start + frame
        field: ntsc.Field = ntsc.FieldOf(settings.use_field, moment)
        if capture.wanted && interleaved { field = .BOTH }
        for y in 0 ..< height {
            for x in 0 ..< width { for k in 0 ..< 4 { rgba[x * 4 + k] = f32(scaled[y * width + x][k]) / 255 } }
            ntsc.FieldLoadRow(&workspace, ntsc.Field.BOTH if capture.wanted else field, y, rgba)
        }
        workspace.sensed = false
        if interlaced && frame > 0 {
            weaveFields(&workspace, spare, &replay, frame, camera, ntsc.PoolRunner(&pool))
            if !mosh { workspace.previous = {} }
        }
        if mosh && !capture.wanted {                // with a capture the replay below works on the small picture; the full one has no planes for it
            planes: ntsc.MoshPlanes = base_full
            frame_mul: int = 2 if field == .INTERLEAVED_UPPER || field == .INTERLEAVED_LOWER else 1
            if ntsc.MoshReplay(comp, interval, frame, width, height, &planes, workspace.scratch, workspace.previous, u64(u32(settings.random_seed)), frame_mul, moshFrame, &replay, ntsc.PoolRunner(&pool), &cache_full, u64(frame_mul)) {
                workspace.mosh = planes
                workspace.mosh.active = true
            }
        }
        settings.compression.key_frame = ntsc.MoshIsKeyFrame(interval, frame)
        if capture.wanted {
            ntsc.CaptureFromYiq({workspace.y, workspace.i, workspace.q}, width, height, {small.y, small.i, small.q}, capture.width, capture.height, workspace.scratch, capture.aliasing, capture.one_chip, capture.one_field, ntsc.PoolRunner(&pool))
            if mosh {
                planes: ntsc.MoshPlanes = base_small
                if ntsc.MoshReplay(comp, interval, frame, capture.width, capture.height, &planes, small.scratch, small.previous, u64(u32(settings.random_seed)), 1, moshFrame, &replay, ntsc.PoolRunner(&pool), &cache_small, 1) {
                    small.mosh = planes
                    small.mosh.active = true
                }
            }
            ntsc.EffectRunCaptured(&workspace, &small, &settings, field, moment, {1, 1}, ntsc.PoolRunner(&pool))
        } else {
        ntsc.EffectRun(&workspace, &settings, field, moment, {1, 1}, ntsc.PoolRunner(&pool))
        }
        for y in 0 ..< height {
            ntsc.FieldStoreRow(&workspace, y, rgba)
            for x in 0 ..< width { for k in 0 ..< 4 { scaled[y * width + x][k] = u8(clamp(rgba[x * 4 + k] * 255 + 0.5, 0, 255)) } }
        }
        decompose(scaled, alphas, options)
        resize(scaled, width, height, final, out_width, out_height, options.linear)
        if options.sink != nil {
            // the encoder may end first (the sound of the input is shorter than the decoded frames by a frame): the caller reads its exit code
            if _, write_error := os.write(options.sink, slice.reinterpret([]u8, final)); write_error != nil { break }
            written += 1
            continue
        }
        path: string = output
        if frames > 1 { path = fmt.tprintf("%s_%04d.png", strings.trim_suffix(output, ".png"), frame + 1) }
        // the standard helper that wraps pixels in an Image does not compile in this Odin version: the Image is made by hand and borrows the buffer
        out: image.Image = {width = out_width, height = out_height, channels = 4, depth = 8}
        out.pixels = transmute([dynamic]u8)runtime.Raw_Dynamic_Array{data = raw_data(final), len = len(final) * 4, cap = len(final) * 4, allocator = runtime.nil_allocator()}
        if png.save_to_file(path, &out) != nil { fmt.eprintfln("cannot write %s", path); os.exit(1) }
        fmt.println("wrote", path)
        written += 1
    }
    return
}


// What the replay of keyframes needs to load any frame of the input as the planes the effect works on: the picture itself, scaled and composed like the frame being made
MoshFrames :: struct {
    source: ^Source,
    options: Options,
    width, height: int,
    pixels, scaled: [][4]u8,
    rgba: []f32,
    tmp: ntsc.Workspace,
    tmp_storage: []f32,
    capture: ntsc.CaptureSpec,      // set when the camera and the codec work on the capture picture: the frames of the replay come at that size
}

// The two fields of the camera from the frame (in the planes of the workspace) and the frame before: each goes through the sensor on its own, then the lines are woven or blended
weaveFields :: proc(workspace: ^ntsc.Workspace, room: [3][]f32, replay: ^MoshFrames, frame: int, camera: ntsc.Camera, runner: ntsc.Runner) {
    if !moshFrame(replay, frame - 1, room) { return }
    now: ntsc.Rows = ntsc.WorkspaceRows(workspace, 0, workspace.height)
    earlier: ntsc.Rows = now
    earlier.y, earlier.i, earlier.q = room[0], room[1], room[2]
    ntsc.passCameraSensor(&now, camera.sensor, runner)
    ntsc.passCameraSensor(&earlier, camera.sensor, runner)
    planes: [3][]f32 = {workspace.y, workspace.i, workspace.q}
    for plane, p in planes {
        ntsc.CameraWeave(plane, room[p], workspace.scratch, workspace.width, workspace.height, camera.fields)
        copy(plane, workspace.scratch)
    }
    workspace.sensed = true
}

moshFrame :: proc(user: rawptr, frame: int, into: [3][]f32) -> bool {
    replay: ^MoshFrames = cast(^MoshFrames)user
    if frame < 0 || (replay.source.pipe == nil && replay.source.count > 1 && frame >= replay.source.count) { return false }
    if replay.source.pipe != nil && (frame >= replay.source.next || frame < replay.source.next - len(replay.source.ring)) { return false }
    sourceFrame(replay.source, frame, replay.pixels)
    resize(replay.pixels, replay.source.width, replay.source.height, replay.scaled, replay.width, replay.height, replay.options.linear)
    compose(replay.scaled, replay.options)
    for y in 0 ..< replay.height {
        for x in 0 ..< replay.width { for k in 0 ..< 4 { replay.rgba[x * 4 + k] = f32(replay.scaled[y * replay.width + x][k]) / 255 } }
        ntsc.FieldLoadRow(&replay.tmp, .BOTH, y, replay.rgba)
    }
    if replay.capture.wanted {
        c: ntsc.CaptureSpec = replay.capture
        ntsc.CaptureFromYiq({replay.tmp.y, replay.tmp.i, replay.tmp.q}, replay.width, replay.height, into, c.width, c.height, replay.tmp.scratch, c.aliasing, c.one_chip, c.one_field)
        return true
    }
    copy(into[0], replay.tmp.y)
    copy(into[1], replay.tmp.i)
    copy(into[2], replay.tmp.q)
    return true
}

parseOptions :: proc(options: ^Options) {
    number :: proc(i: ^int) -> f64 {
        i^ += 1
        if i^ >= len(os.args) { fmt.eprintln(USAGE); os.exit(2) }
        value, ok := strconv.parse_f64(os.args[i^])
        if !ok || value <= 0 { fmt.eprintln(USAGE); os.exit(2) }
        return value
    }
    for i := 3; i < len(os.args); i += 1 {
        switch os.args[i] {
        case "--frames": options.frames = max(int(number(&i)), 1)
        case "--start": options.start = int(number(&i))
        case "--fps": options.fps = max(int(number(&i)), 1)
        case "--threads": options.threads = max(int(number(&i)), 1)
        case "--preset":
            i += 1
            data, err := os.read_entire_file(os.args[i] if i < len(os.args) else "", context.temp_allocator)
            if err != nil { fmt.eprintfln("cannot read the preset %s", os.args[i] if i < len(os.args) else ""); os.exit(2) }
            if _, ok := ntsc.PresetRead(string(data), &options.values); !ok { fmt.eprintfln("%s holds no settings of ntsc-rs", os.args[i]); os.exit(2) }
        case "--save-preset":
            i += 1
            if i >= len(os.args) { fmt.eprintln(USAGE); os.exit(2) }
            options.save_preset = os.args[i]
        case "--crf": options.crf = clamp(int(number(&i)), 0, 51)
        case "--keep-frames": options.keep_frames = true
        case "--strip": options.strip = int(number(&i))
        case "--scale-in": options.scale_in = number(&i)
        case "--scale-out": options.scale_out = number(&i)
        case "--background":
            i += 1
            hex, ok := strconv.parse_int(os.args[i] if i < len(os.args) else "", 16)
            if !ok || len(os.args[i]) != 6 { fmt.eprintln(USAGE); os.exit(2) }
            options.flatten = true
            options.background = {f32(hex >> 16 & 255) / 255, f32(hex >> 8 & 255) / 255, f32(hex & 255) / 255}
        case "--resample":
            i += 1
            if i >= len(os.args) || (os.args[i] != "nearest" && os.args[i] != "linear") { fmt.eprintln(USAGE); os.exit(2) }
            options.linear = os.args[i] == "linear"
        case "--set":
            i += 1
            if i >= len(os.args) || !setControl(&options.values, os.args[i]) { fmt.eprintfln("cannot set %s (see --list)", os.args[i] if i < len(os.args) else ""); os.exit(2) }
        case: fmt.eprintln(USAGE); os.exit(2)
        }
    }
}

// The picture as the effect sees it: transparency flattened onto the background (black unless --background), opaque
compose :: proc(pixels: [][4]u8, options: Options) {
    for &pixel in pixels {
        alpha: f32 = f32(pixel.a) / 255
        for k in 0 ..< 3 {
            behind: f32 = options.background[k] if options.flatten else 0
            pixel[k] = u8(clamp((f32(pixel[k]) / 255 * alpha + behind * (1 - alpha)) * 255 + 0.5, 0, 255))
        }
        pixel.a = 255
    }
}

// The result as it is written: opaque on a background, otherwise the colour taken back off black (straight alpha) with the alpha of the input
decompose :: proc(pixels: [][4]u8, alphas: []u8, options: Options) {
    for &pixel, i in pixels {
        if options.flatten { pixel.a = 255; continue }
        alpha: f32 = f32(alphas[i]) / 255
        for k in 0 ..< 3 { pixel[k] = u8(clamp(f32(pixel[k]) / alpha + 0.5, 0, 255)) if alpha > 0 else 0 }
        pixel.a = alphas[i]
    }
}

// The size a frame has after scaling by `factor` (at least one pixel)
scaledSize :: proc(width, height: int, factor: f64) -> (int, int) {
    return max(int(f64(width) * factor + 0.5), 1), max(int(f64(height) * factor + 0.5), 1)
}

// A file, a folder of PNG files or a strip
sourceOpen :: proc(path: string, options: Options) -> (source: Source) {
    if os.is_directory(path) {
        files, err := os.read_all_directory_by_path(path, context.temp_allocator)
        if err != nil { fmt.eprintfln("cannot read the folder %s", path); os.exit(1) }
        for file in files {
            if file.type != .Directory && strings.has_suffix(strings.to_lower(file.name, context.temp_allocator), ".png") { append(&source.files, strings.clone(fmt.tprintf("%s/%s", path, file.name))) }
        }
        slice.sort(source.files[:])
        if len(source.files) == 0 { fmt.eprintfln("no PNG files in %s", path); os.exit(1) }
        source.count = len(source.files)
        first: ^image.Image = load(source.files[0])
        source.width, source.height = first.width, first.height
        image.destroy(first)
        return
    }
    source.strip = load(path)
    source.width, source.height, source.count = source.strip.width, source.strip.height, 1
    if options.strip > 1 {
        if source.width % options.strip != 0 { fmt.eprintfln("%d pixels do not split into %d frames", source.width, options.strip); os.exit(1) }
        source.width /= options.strip
        source.count = options.strip
    }
    return
}

// RGBA bytes of one frame
sourceFrame :: proc(source: ^Source, index: int, pixels: [][4]u8) {
    if source.pipe != nil {
        copy(pixels, source.ring[index % len(source.ring)])
        return
    }
    if len(source.files) > 0 {
        picture: ^image.Image = load(source.files[index])
        defer image.destroy(picture)
        if picture.width != source.width || picture.height != source.height {
            fmt.eprintfln("%s is %dx%d, the first frame is %dx%d", source.files[index], picture.width, picture.height, source.width, source.height)
            os.exit(1)
        }
        copy(pixels, slice.reinterpret([][4]u8, picture.pixels[:]))
        return
    }
    // a strip: frame i is the i-th block of columns (a single picture when the count is one)
    strip_width: int = source.strip.width
    all: [][4]u8 = slice.reinterpret([][4]u8, source.strip.pixels[:])
    left: int = (index % source.count) * source.width
    for y in 0 ..< source.height { copy(pixels[y * source.width:(y + 1) * source.width], all[y * strip_width + left:][:source.width]) }
}

// Read frames from the pipe until `frame` is in the ring; false at the end of the video
streamAdvance :: proc(source: ^Source, frame: int) -> bool {
    for source.next <= frame {
        bytes: []u8 = slice.reinterpret([]u8, source.ring[source.next % len(source.ring)])
        got: int
        for got < len(bytes) {
            n, read_error := os.read(source.pipe, bytes[got:])
            if n <= 0 || read_error != nil { return false }
            got += n
        }
        source.next += 1
    }
    return true
}

// How many frames a replay reaches back: the frames since the last keyframe when the decoder errors persist (datamosh, lost blocks, motion), the one before for woven fields, else the frame itself
replayDepth :: proc(options: Options) -> int {
    settings: ntsc.Settings = ntsc.SettingsFromValues(options.values)
    comp: ntsc.Compression = settings.compression
    interval: int = ntsc.MoshInterval(comp.keyframes, f64(options.fps))
    mosh: bool = comp.enabled && interval > 0 && (comp.datamosh > 0 || (comp.motion != .NONE && comp.motion_speed != 0) || (comp.loss > 0 && comp.concealment == .LAST_PICTURE))
    if mosh { return interval + 2 }
    return 2
}

load :: proc(path: string) -> ^image.Image {
    picture, err := png.load_from_file(path, {.alpha_add_if_missing})
    if err != nil || picture == nil { fmt.eprintfln("cannot read %s (%v)", path, err); os.exit(1) }
    if picture.depth != 8 || picture.channels != 4 { fmt.eprintfln("%s: only 8 bit pictures are read", path); os.exit(1) }
    return picture
}

// A resize that keeps the pixel centres: nearest takes the pixel under the centre, linear mixes the four around it
resize :: proc(from: [][4]u8, from_width, from_height: int, to: [][4]u8, to_width, to_height: int, linear: bool) {
    for y in 0 ..< to_height {
        fy: f32 = (f32(y) + 0.5) * f32(from_height) / f32(to_height) - 0.5
        for x in 0 ..< to_width {
            fx: f32 = (f32(x) + 0.5) * f32(from_width) / f32(to_width) - 0.5
            if !linear {
                sx, sy: int = clamp(int(fx + 0.5), 0, from_width - 1), clamp(int(fy + 0.5), 0, from_height - 1)
                to[y * to_width + x] = from[sy * from_width + sx]
                continue
            }
            x0, y0: int = int(max(fx, 0)), int(max(fy, 0))        // truncation is the floor of a value that is not negative
            x1, y1: int = min(x0 + 1, from_width - 1), min(y0 + 1, from_height - 1)
            tx, ty: f32 = clamp(fx - f32(x0), 0, 1), clamp(fy - f32(y0), 0, 1)
            for k in 0 ..< 4 {
                top: f32 = f32(from[y0 * from_width + x0][k]) * (1 - tx) + f32(from[y0 * from_width + x1][k]) * tx
                bottom: f32 = f32(from[y1 * from_width + x0][k]) * (1 - tx) + f32(from[y1 * from_width + x1][k]) * tx
                to[y * to_width + x][k] = u8(top * (1 - ty) + bottom * ty + 0.5)
            }
        }
    }
}

// "name=value": the control of that name, the value held to its range
setControl :: proc(values: ^ntsc.ControlValues, text: string) -> bool {
    name, _, value_text := strings.partition(text, "=")
    value: f64
    switch value_text {
    case "on", "true": value = 1
    case "off", "false": value = 0
    case:
        parsed, ok := strconv.parse_f64(value_text)
        if !ok { return false }
        value = parsed
    }
    for info, control in ntsc.CONTROLS {
        if string(info.name) == name { values[control] = ntsc.ControlClamp(control, value); return true }
    }
    return false
}

@(test)
test_resize_keeps_hard_pixels_and_mixes_for_linear :: proc(t: ^testing.T) {
    from: [2][4]u8 = {{0, 0, 0, 255}, {200, 100, 50, 255}}
    nearest: [4][4]u8
    resize(from[:], 2, 1, nearest[:], 4, 1, false)
    testing.expect_value(t, nearest, [4][4]u8{from[0], from[0], from[1], from[1]})     // every source pixel becomes a block
    smooth: [4][4]u8
    resize(from[:], 2, 1, smooth[:], 4, 1, true)
    testing.expect_value(t, smooth[0], from[0])                                       // the ends stay
    testing.expect_value(t, smooth[3], from[1])
    testing.expect(t, smooth[1][0] > 0 && smooth[1][0] < smooth[2][0] && smooth[2][0] < 200, "in between is a mix")
    back: [2][4]u8
    resize(nearest[:], 4, 1, back[:], 2, 1, false)
    testing.expect_value(t, back, from)                                                // up and down again loses nothing
    width, height := scaledSize(16, 3, 0.5)
    testing.expect_value(t, width, 8)
    testing.expect_value(t, height, 2)                                                // 1.5 rounds up
    width, height = scaledSize(1, 1, 0.1)
    testing.expect_value(t, width, 1)                                                 // never empty
}

@(test)
test_transparency_is_flattened_and_comes_back :: proc(t: ^testing.T) {
    pixels: [3][4]u8 = {{200, 100, 50, 255}, {200, 100, 50, 128}, {9, 9, 9, 0}}
    alphas: [3]u8 = {255, 128, 0}
    compose(pixels[:], {})
    testing.expect_value(t, pixels[0], [4]u8{200, 100, 50, 255})            // opaque is untouched
    testing.expect_value(t, pixels[1], [4]u8{100, 50, 25, 255})             // half transparent on black is half as bright
    testing.expect_value(t, pixels[2], [4]u8{0, 0, 0, 255})                 // fully transparent has no colour
    decompose(pixels[:], alphas[:], {})
    testing.expect_value(t, pixels[0], [4]u8{200, 100, 50, 255})
    testing.expect_value(t, pixels[1], [4]u8{199, 100, 50, 128})            // the colour comes back up to a rounding step
    testing.expect_value(t, pixels[2][3], 0)                                // and the alpha is the input one
    flat: [1][4]u8 = {{200, 100, 50, 0}}
    options: Options = {flatten = true, background = {1, 1, 1}}
    compose(flat[:], options)
    testing.expect_value(t, flat[0], [4]u8{255, 255, 255, 255})             // nothing there: the background
    decompose(flat[:], alphas[2:], options)
    testing.expect_value(t, flat[0][3], 255)
}

// A generated strip of 4 frames (each 6x3, a different grey and a transparent corner) through the whole path: cut, enlarge, effect, shrink, write
@(test)
test_a_strip_becomes_a_sequence_of_scaled_pictures :: proc(t: ^testing.T) {
    // not the TEMP variable: only Windows has it
    temp, temp_error := os.temp_dir(context.temp_allocator)
    testing.expect(t, temp_error == nil)
    folder: string = fmt.tprintf("%s/ntsc_png_test", temp)
    _ = os.make_directory_all(folder)
    strip: [4 * 6 * 3][4]u8
    for y in 0 ..< 3 { for x in 0 ..< 24 { strip[y * 24 + x] = {u8(40 + x / 6 * 60), u8(40 + x / 6 * 60), u8(40 + x / 6 * 60), 255} } }
    strip[0][3] = 0
    input: image.Image = {width = 24, height = 3, channels = 4, depth = 8}
    input.pixels = transmute([dynamic]u8)runtime.Raw_Dynamic_Array{data = raw_data(strip[:]), len = len(strip) * 4, cap = len(strip) * 4, allocator = runtime.nil_allocator()}
    input_path: string = fmt.tprintf("%s/strip.png", folder)
    testing.expect(t, png.save_to_file(input_path, &input) == nil)
    options: Options = {frames = 1, strip = 4, threads = 2, scale_in = 4, scale_out = 0.5, values = ntsc.ControlDefaults()}
    output_path: string = fmt.tprintf("%s/out.png", folder)
    testing.expect_value(t, Render(input_path, output_path, options), 4)
    // 6x3 enlarged by 4 and halved is 12x6
    for frame in 1 ..= 4 {
        path: string = fmt.tprintf("%s/out_%04d.png", folder, frame)
        picture, err := png.load_from_file(path, {.alpha_add_if_missing})
        testing.expect(t, err == nil && picture != nil, "the frame was written")
        if picture == nil { continue }
        testing.expect_value(t, picture.width, 12)
        testing.expect_value(t, picture.height, 6)
        pixels: [][4]u8 = slice.reinterpret([][4]u8, picture.pixels[:])
        testing.expect_value(t, pixels[0].a, u8(0) if frame == 1 else u8(255))      // the transparent corner of the first frame stays transparent
        testing.expect_value(t, pixels[len(pixels) - 1].a, 255)
        image.destroy(picture)
        _ = os.remove(path)
    }
    _ = os.remove(input_path)
}

@(test)
test_a_streamed_video_goes_through_a_ring_and_out_to_the_encoder :: proc(t: ^testing.T) {
    // frames come through a pipe (a decoder), go out to another (an encoder): no file, the ring holds the two frames a replay can reach
    in_read, in_write, in_error := os.pipe()
    out_read, out_write, out_error := os.pipe()
    testing.expect(t, in_error == nil && out_error == nil)
    FRAME_WIDTH, FRAME_HEIGHT :: 8, 4
    frame: [FRAME_WIDTH * FRAME_HEIGHT][4]u8
    for index in 0 ..< 3 {
        for &pixel, k in frame { pixel = {u8(40 + index * 60), u8(k * 7), 90, 255} }
        _, write_error := os.write(in_write, slice.reinterpret([]u8, frame[:]))
        testing.expect(t, write_error == nil)
    }
    os.close(in_write)
    options: Options = {frames = 1, threads = 2, fps = 24, scale_in = 1, scale_out = 1, values = ntsc.ControlDefaults()}
    options.stream = Source{pipe = in_read, width = FRAME_WIDTH, height = FRAME_HEIGHT, count = 3}
    options.stream.ring = make([][][4]u8, 2)
    for &slot in options.stream.ring { slot = make([][4]u8, FRAME_WIDTH * FRAME_HEIGHT) }
    defer { for slot in options.stream.ring { delete(slot) }; delete(options.stream.ring) }
    options.sink = out_write
    testing.expect_value(t, Render("", "", options), 3)
    os.close(out_write)
    got: [4 * FRAME_WIDTH * FRAME_HEIGHT * 4]u8
    total: int
    for {
        n, read_error := os.read(out_read, got[total:])
        if n <= 0 || read_error != nil { break }
        total += n
    }
    os.close(out_read)
    os.close(in_read)
    testing.expect_value(t, total, 3 * FRAME_WIDTH * FRAME_HEIGHT * 4)
}

