package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "../../../../ffmpeg_setup"

// Video in and out through ffmpeg (found or downloaded by ffmpeg_setup): the video is cut into a folder of PNG frames, the folder goes through `Render` like any sequence (so keyframes, datamosh and the
// camera replay frames of the last keyframe: a file per frame gives the random access they need), and the result frames are encoded again with the sound of the input.
// The frames live next to the output in `<output>.frames/` and are deleted after, unless --keep-frames is given. The price of this route is disk (a 1080p minute is about 10 GB of PNG); the quality is the same as for pictures.

VIDEO_SUFFIXES :: [?]string{".mp4", ".mov", ".mkv", ".webm", ".avi", ".m4v", ".gif"}

// Is this a file that ffmpeg should open (by its name)
IsVideoPath :: proc(path: string) -> bool {
    lower: string = strings.to_lower(path, context.temp_allocator)
    for suffix in VIDEO_SUFFIXES { if strings.has_suffix(lower, suffix) { return true } }
    return false
}

// "30000/1001" or "25" as frames per second, 0 when it is neither
ParseFrameRate :: proc(text: string) -> f64 {
    trimmed: string = strings.trim_space(text)
    if slash := strings.index_byte(trimmed, '/'); slash > 0 {
        top, top_ok := strconv.parse_f64(trimmed[:slash])
        bottom, bottom_ok := strconv.parse_f64(trimmed[slash + 1:])
        return top / bottom if top_ok && bottom_ok && bottom > 0 else 0
    }
    value, ok := strconv.parse_f64(trimmed)
    return value if ok else 0
}

// ffprobe sits beside ffmpeg (the same folder, or in PATH when ffmpeg is)
ffprobeOf :: proc(ffmpeg: string) -> string {
    if ffmpeg == "ffmpeg" { return "ffprobe" }
    name: string = "ffprobe.exe" when ODIN_OS == .Windows else "ffprobe"
    slash: int = max(strings.last_index_byte(ffmpeg, '/'), strings.last_index_byte(ffmpeg, '\\'))
    if slash < 0 { return name }
    return fmt.tprintf("%s%s", ffmpeg[:slash + 1], name)
}

videoFail :: proc(what: string, stderr: []u8) {
    fmt.eprintfln("%s failed:\n%s", what, strings.trim_space(string(stderr)))
    os.exit(1)
}

// The arguments that encode the frames (and the sound of the input) as the file `output`, by its suffix
EncodeArguments :: proc(ffmpeg, frames_pattern, input, output: string, fps: f64, crf: int, allocator := context.temp_allocator) -> []string {
    args: [dynamic]string
    args.allocator = allocator
    append(&args, ffmpeg, "-y", "-v", "error", "-framerate", fmt.aprintf("%v", fps, allocator = allocator), "-i", frames_pattern)
    lower: string = strings.to_lower(output, allocator)
    if strings.has_suffix(lower, ".gif") {
        append(&args, output)
        return args[:]
    }
    // the sound (when there is one) is taken from the input; yuv420p needs even sizes, the PNG frames may be odd
    append(&args, "-i", input, "-map", "0:v:0", "-map", "1:a:0?", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2")
    if strings.has_suffix(lower, ".webm") {
        append(&args, "-c:v", "libvpx-vp9", "-crf", fmt.aprintf("%d", crf + 12, allocator = allocator), "-b:v", "0", "-c:a", "libopus")
    } else {
        append(&args, "-c:v", "libx264", "-crf", fmt.aprintf("%d", crf, allocator = allocator), "-pix_fmt", "yuv420p", "-c:a", "aac")
    }
    append(&args, "-shortest", output)
    return args[:]
}

// Video file in, video file out
RenderVideo :: proc(input, output: string, given: Options, crf: int, keep_frames: bool) {
    ffmpeg, error := ffmpeg_setup.FfmpegEnsure()
    if error != .NONE {
        fmt.eprintfln("no ffmpeg (%v): install it, or set FFMPEG to its path (%s)", error, "on macOS: brew install ffmpeg")
        os.exit(1)
    }
    if ffmpeg.downloaded { fmt.println("downloaded ffmpeg to", ffmpeg.path) }
    work: string = fmt.aprintf("%s.frames", output)
    out_work: string = fmt.aprintf("%s.out", work)
    defer if !keep_frames { os.remove_all(work); os.remove_all(out_work) }
    os.remove_all(work)
    os.remove_all(out_work)
    if os.make_directory_all(work) != nil || os.make_directory_all(out_work) != nil { fmt.eprintfln("cannot make %s", work); os.exit(1) }

    options: Options = given
    probe_state, probe_out, probe_err, probe_error := os.process_exec({command = {ffprobeOf(ffmpeg.path), "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=r_frame_rate", "-of", "csv=p=0", input}}, context.temp_allocator)
    fps: f64 = 0
    if probe_error == nil && probe_state.exit_code == 0 { fps = ParseFrameRate(string(probe_out)) }
    if fps <= 0 { fps = 24; if probe_error != nil || probe_state.exit_code != 0 { fmt.eprintfln("ffprobe did not answer (%s), 24 frames a second are assumed", strings.trim_space(string(probe_err))) } }
    if !explicitFps() { options.fps = max(int(fps + 0.5), 1) }

    fmt.println("cutting", input, "into frames")
    state, _, stderr, run_error := os.process_exec({command = {ffmpeg.path, "-y", "-v", "error", "-i", input, "-an", "-sn", "-fps_mode", "passthrough", fmt.tprintf("%s/%%06d.png", work)}}, context.temp_allocator)
    if run_error != nil || state.exit_code != 0 { videoFail("cutting the video", stderr) }

    written: int = Render(work, fmt.tprintf("%s/out.png", out_work), options)
    if written == 0 { fmt.eprintln("no frames were made"); os.exit(1) }

    fmt.println("encoding", output)
    args: []string = EncodeArguments(ffmpeg.path, fmt.tprintf("%s/out_%%04d.png", out_work), input, output, fps, crf)
    state, _, stderr, run_error = os.process_exec({command = args}, context.temp_allocator)
    if run_error != nil || state.exit_code != 0 { videoFail("encoding", stderr) }
    fmt.println("wrote", output)
}

// Was --fps given by hand (then it wins over the rate of the video)
explicitFps :: proc() -> bool {
    for arg in os.args[3:] { if arg == "--fps" { return true } }
    return false
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_video_names_and_frame_rates_are_told_apart :: proc(t: ^testing.T) {
    testing.expect(t, IsVideoPath("clip.MP4") && IsVideoPath("a/b.webm") && !IsVideoPath("frame.png") && !IsVideoPath("folder"))
    testing.expect(t, abs(ParseFrameRate("30000/1001\n") - 29.97) < 0.01)
    testing.expect_value(t, ParseFrameRate("25"), 25)
    testing.expect_value(t, ParseFrameRate("0/0"), 0)
    testing.expect_value(t, ParseFrameRate("N/A"), 0)
}

@(test)
test_the_encoder_arguments_follow_the_suffix :: proc(t: ^testing.T) {
    mp4: []string = EncodeArguments("ffmpeg", "f_%04d.png", "in.mp4", "out.mp4", 25, 18)
    testing.expect(t, slice_has(mp4, "libx264") && slice_has(mp4, "1:a:0?") && mp4[len(mp4) - 1] == "out.mp4")
    gif: []string = EncodeArguments("ffmpeg", "f_%04d.png", "in.mp4", "out.gif", 25, 18)
    testing.expect(t, !slice_has(gif, "libx264") && !slice_has(gif, "1:a:0?") && gif[len(gif) - 1] == "out.gif")
    testing.expect_value(t, ffprobeOf("ffmpeg"), "ffprobe")
    testing.expect(t, strings.has_prefix(ffprobeOf("C:/cache/bin/ffmpeg.exe"), "C:/cache/bin/ffprobe"))
}

@(private = "file")
slice_has :: proc(items: []string, wanted: string) -> bool {
    for item in items { if item == wanted { return true } }
    return false
}
