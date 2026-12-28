package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../../../ffmpeg_setup"
import pcap "../../../../process_capture"

// Video in and out through ffmpeg (found or downloaded by ffmpeg_setup): the video is cut into a folder of PNG frames, the folder goes through `Render` like any sequence (so keyframes, datamosh and the
// camera replay frames of the last keyframe: a file per frame gives the random access they need), and the result frames are encoded again with the sound of the input.
// That is the route of --keep-frames (and of a replay too deep for memory); by default the video is streamed (`RenderVideoStreamed`, below, no file). The frames live next to the output in `<output>.frames/` and are deleted after, unless --keep-frames is given. The price of this route is disk (a 1080p minute is about 10 GB of PNG); the quality is the same as for pictures.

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
    if !keep_frames && RenderVideoStreamed(ffmpeg, input, output, given, crf) { return }
    work: string = fmt.aprintf("%s.frames", output)
    out_work: string = fmt.aprintf("%s.out", work)
    defer if !keep_frames { os.remove_all(work); os.remove_all(out_work) }
    os.remove_all(work)
    os.remove_all(out_work)
    if os.make_directory_all(work) != nil || os.make_directory_all(out_work) != nil { fmt.eprintfln("cannot make %s", work); os.exit(1) }

    options: Options = given
    probe_state, probe_out, probe_err, probe_error := pcap.Exec({command = {ffmpeg_setup.FfprobeOf(ffmpeg.path), "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=r_frame_rate", "-of", "csv=p=0", input}}, context.temp_allocator)
    fps: f64 = 0
    if probe_error == nil && probe_state.exit_code == 0 { fps = ffmpeg_setup.ParseFrameRate(string(probe_out)) }
    if fps <= 0 { fps = 24; if probe_error != nil || probe_state.exit_code != 0 { fmt.eprintfln("ffprobe did not answer (%s), 24 frames a second are assumed", strings.trim_space(string(probe_err))) } }
    if !explicitFps() { options.fps = max(int(fps + 0.5), 1) }

    fmt.println("cutting", input, "into frames")
    state, _, stderr, run_error := pcap.Exec({command = {ffmpeg.path, "-y", "-v", "error", "-i", input, "-an", "-sn", "-fps_mode", "passthrough", fmt.tprintf("%s/%%06d.png", work)}}, context.temp_allocator)
    if run_error != nil || state.exit_code != 0 { videoFail("cutting the video", stderr) }

    written: int = Render(work, fmt.tprintf("%s/out.png", out_work), options)
    if written == 0 { fmt.eprintln("no frames were made"); os.exit(1) }

    fmt.println("encoding", output)
    args: []string = ffmpeg_setup.EncodeArguments(ffmpeg.path, fmt.tprintf("%s/out_%%04d.png", out_work), input, output, fps, crf)
    state, _, stderr, run_error = pcap.Exec({command = args}, context.temp_allocator)
    if run_error != nil || state.exit_code != 0 { videoFail("encoding", stderr) }
    fmt.println("wrote", output)
}

// Was --fps given by hand (then it wins over the rate of the video)
explicitFps :: proc() -> bool {
    for arg in os.args[3:] { if arg == "--fps" { return true } }
    return false
}

// The streamed route: ffmpeg decodes into a pipe, the frames go through `Render` one at a time (a ring keeps those a replay of keyframes reaches back to) and a second ffmpeg encodes from its
// standard input: no frame on disk. False when the job needs the files (a replay deeper than the memory limit), then the caller takes the PNG route.
STREAM_RING_BYTES :: 1 << 30

RenderVideoStreamed :: proc(ffmpeg: ffmpeg_setup.Ffmpeg, input, output: string, given: Options, crf: int) -> bool {
    info, probed := ffmpeg_setup.FfprobeVideo(ffmpeg.path, input)
    if !probed || info.width <= 0 || info.height <= 0 { return false }
    options: Options = given
    fps: f64 = info.fps if info.fps > 0 else 24
    if !explicitFps() { options.fps = max(int(fps + 0.5), 1) }
    depth: int = replayDepth(options)
    frame_bytes: int = info.width * info.height * 4
    if depth * frame_bytes > STREAM_RING_BYTES { fmt.println("the replay reaches back too far for memory: using the PNG route"); return false }

    log_path: string = fmt.tprintf("%s.log", output)
    log, log_error := os.create(log_path)
    if log_error != nil { return false }
    defer { os.close(log); os.remove(log_path) }
    decode_read, decode_write, pipe_error := os.pipe()
    if pipe_error != nil { return false }
    encode_read, encode_write, pipe_error2 := os.pipe()
    if pipe_error2 != nil { return false }
    ffmpeg_setup.PipeKeepOurEnd(decode_read)         // a child must not hold the end we keep: it would never see the end of its pipe
    ffmpeg_setup.PipeKeepOurEnd(encode_write)
    decoder, decoder_error := os.process_start({command = {ffmpeg.path, "-v", "error", "-i", input, "-an", "-sn", "-f", "rawvideo", "-pix_fmt", "rgba", "-"}, stdout = decode_write, stderr = log})
    os.close(decode_write)
    if decoder_error != nil { os.close(decode_read); os.close(encode_read); os.close(encode_write); return false }
    // the frames are written at the size of the output (the scale options may change it)
    in_width, in_height: int = scaledSize(info.width, info.height, options.scale_in)
    out_width, out_height: int = scaledSize(in_width, in_height, options.scale_out)
    raw: []string = {"-f", "rawvideo", "-pix_fmt", "rgba", "-s", fmt.tprintf("%dx%d", out_width, out_height), "-framerate", fmt.tprintf("%v", fps), "-i", "pipe:0"}
    encoder, encoder_error := os.process_start({command = ffmpeg_setup.EncodeArgumentsFrom(ffmpeg.path, raw, input, output, crf), stdin = encode_read, stderr = log})
    os.close(encode_read)
    if encoder_error != nil { os.close(decode_read); os.close(encode_write); _ = os.process_kill(decoder); _, _ = os.process_wait(decoder); return false }

    options.stream = Source{pipe = decode_read, width = info.width, height = info.height, count = max(info.frames, 2)}
    options.stream.ring = make([][][4]u8, depth)
    for &slot in options.stream.ring { slot = make([][4]u8, info.width * info.height) }
    defer { for slot in options.stream.ring { delete(slot) }; delete(options.stream.ring) }
    options.sink = encode_write
    fmt.println("streaming", input, "->", output)
    written: int = Render(input, output, options)
    os.close(decode_read)
    os.close(encode_write)
    decoded, _ := os.process_wait(decoder)
    encoded, _ := os.process_wait(encoder)
    if written == 0 || encoded.exit_code != 0 {
        os.flush(log)
        text, _ := os.read_entire_file(log_path, context.temp_allocator)
        videoFail("streaming", transmute([]u8)strings.trim_space(string(text)))
    }
    _ = decoded
    fmt.println("wrote", output)
    return true
}
