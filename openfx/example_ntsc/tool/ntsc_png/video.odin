package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../../../../ffmpeg_setup"

// Video in and out through ffmpeg (found or downloaded by ffmpeg_setup): the video is cut into a folder of PNG frames, the folder goes through `Render` like any sequence (so keyframes, datamosh and the
// camera replay frames of the last keyframe: a file per frame gives the random access they need), and the result frames are encoded again with the sound of the input.
// The frames live next to the output in `<output>.frames/` and are deleted after, unless --keep-frames is given. The price of this route is disk (a 1080p minute is about 10 GB of PNG); the quality is the same as for pictures.

videoFail :: proc(what: string, stderr: []u8) {
    fmt.eprintfln("%s failed:\n%s", what, strings.trim_space(string(stderr)))
    os.exit(1)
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
    probe_state, probe_out, probe_err, probe_error := os.process_exec({command = {ffmpeg_setup.FfprobeOf(ffmpeg.path), "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=r_frame_rate", "-of", "csv=p=0", input}}, context.temp_allocator)
    fps: f64 = 0
    if probe_error == nil && probe_state.exit_code == 0 { fps = ffmpeg_setup.ParseFrameRate(string(probe_out)) }
    if fps <= 0 { fps = 24; if probe_error != nil || probe_state.exit_code != 0 { fmt.eprintfln("ffprobe did not answer (%s), 24 frames a second are assumed", strings.trim_space(string(probe_err))) } }
    if !explicitFps() { options.fps = max(int(fps + 0.5), 1) }

    fmt.println("cutting", input, "into frames")
    state, _, stderr, run_error := os.process_exec({command = {ffmpeg.path, "-y", "-v", "error", "-i", input, "-an", "-sn", "-fps_mode", "passthrough", fmt.tprintf("%s/%%06d.png", work)}}, context.temp_allocator)
    if run_error != nil || state.exit_code != 0 { videoFail("cutting the video", stderr) }

    written: int = Render(work, fmt.tprintf("%s/out.png", out_work), options)
    if written == 0 { fmt.eprintln("no frames were made"); os.exit(1) }

    fmt.println("encoding", output)
    args: []string = ffmpeg_setup.EncodeArguments(ffmpeg.path, fmt.tprintf("%s/out_%%04d.png", out_work), input, output, fps, crf)
    state, _, stderr, run_error = os.process_exec({command = args}, context.temp_allocator)
    if run_error != nil || state.exit_code != 0 { videoFail("encoding", stderr) }
    fmt.println("wrote", output)
}

// Was --fps given by hand (then it wins over the rate of the video)
explicitFps :: proc() -> bool {
    for arg in os.args[3:] { if arg == "--fps" { return true } }
    return false
}
