#+build !js
// Finds ffmpeg, or downloads it once into a per user cache folder (never into a repository), so programs that need it work on a fresh computer.
// Order: the environment variable FFMPEG (a full path), then `ffmpeg` in PATH, then the cache; only when all fail `FfmpegEnsure` downloads.
package ffmpeg_setup

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import pcap "../../process_capture"

// Where the builds come from: the GitHub releases of BtbN (static GPL builds with x264 and the other encoders; downloaded by the user's computer, not distributed by us).
// The release has a `checksums.sha256` file that the download is checked against.
RELEASE_URL :: "https://github.com/BtbN/FFmpeg-Builds/releases/latest/download/"

Error :: enum {
    NONE,
    UNSUPPORTED_PLATFORM,   // no build is known for this system: install ffmpeg yourself (package manager) or set FFMPEG
    DOWNLOAD_FAILED,        // curl failed (no network, no curl)
    CHECKSUM_FAILED,        // the file is not the one the release lists: it is deleted
    EXTRACT_FAILED,         // tar failed or the archive has no ffmpeg in it
    NO_CACHE_DIR,           // the folder for the cache could not be made
}

Ffmpeg :: struct {
    path:       string,     // what to run: a full path, or "ffmpeg" when it was found in PATH
    downloaded: bool,       // this call downloaded it
}

// The archive name of this system in the release, "" when there is none
FfmpegArchiveName :: proc() -> string {
    when ODIN_OS == .Windows && ODIN_ARCH == .amd64 { return "ffmpeg-master-latest-win64-gpl.zip" }
    else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 { return "ffmpeg-master-latest-linux64-gpl.tar.xz" }
    else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 { return "ffmpeg-master-latest-linuxarm64-gpl.tar.xz" }
    else { return "" }
}

// The folder of the cache: `<user cache>/odin_utilities/ffmpeg`, or `override` when it is not empty (tests, a shared disk); allocated with `allocator`
FfmpegCacheDir :: proc(override: string, allocator := context.allocator) -> (dir: string, ok: bool) {
    if override != "" { return strings.clone(override, allocator), true }
    base, error := os.user_cache_dir(allocator)
    if error != nil { return "", false }
    defer delete(base, allocator)
    joined, join_error := os.join_path({base, "odin_utilities", "ffmpeg"}, allocator)
    return joined, join_error == nil
}

// The executable of the cache folder
FfmpegCachedPath :: proc(cache_dir: string, allocator := context.allocator) -> string {
    name: string = "ffmpeg.exe" when ODIN_OS == .Windows else "ffmpeg"
    joined, _ := os.join_path({cache_dir, "bin", name}, allocator)
    return joined
}

// Does this program start and say its version
FfmpegWorks :: proc(path: string) -> bool {
    state, _, _, error := pcap.Exec({command = {path, "-version"}}, context.temp_allocator)
    return error == nil && state.exit_code == 0
}

// Looks for ffmpeg without downloading. `cache_dir` "" is the default cache. The path is allocated with `allocator`.
FfmpegFind :: proc(cache_dir: string = "", allocator := context.allocator) -> (ffmpeg: Ffmpeg, found: bool) {
    if from_env, has := os.lookup_env("FFMPEG", context.temp_allocator); has && from_env != "" && FfmpegWorks(from_env) {
        return {path = strings.clone(from_env, allocator)}, true
    }
    if FfmpegWorks("ffmpeg") { return {path = strings.clone("ffmpeg", allocator)}, true }
    dir, dir_ok := FfmpegCacheDir(cache_dir, context.temp_allocator)
    if !dir_ok { return {}, false }
    cached: string = FfmpegCachedPath(dir, context.temp_allocator)
    if os.exists(cached) && FfmpegWorks(cached) { return {path = strings.clone(cached, allocator)}, true }
    return {}, false
}

// Finds ffmpeg, else downloads it
FfmpegEnsure :: proc(cache_dir: string = "", allocator := context.allocator) -> (ffmpeg: Ffmpeg, error: Error) {
    if found, ok := FfmpegFind(cache_dir, allocator); ok { return found, .NONE }
    return FfmpegDownload(cache_dir, allocator)
}

// Downloads ffmpeg into the cache (about 100 MB, once), checks it against the checksum of the release and unpacks `ffmpeg` and `ffprobe`; it does not look in PATH first
FfmpegDownload :: proc(cache_dir: string = "", allocator := context.allocator) -> (ffmpeg: Ffmpeg, error: Error) {
    archive_name: string = FfmpegArchiveName()
    if archive_name == "" { return {}, .UNSUPPORTED_PLATFORM }
    dir, dir_ok := FfmpegCacheDir(cache_dir, context.temp_allocator)
    if !dir_ok { return {}, .NO_CACHE_DIR }
    if !os.exists(dir) && os.make_directory_all(dir) != nil { return {}, .NO_CACHE_DIR }

    archive, _ := os.join_path({dir, archive_name}, context.temp_allocator)
    sums_path, _ := os.join_path({dir, "checksums.sha256"}, context.temp_allocator)
    if !download(fmt.tprintf("%s%s", RELEASE_URL, archive_name), archive) { return {}, .DOWNLOAD_FAILED }
    defer os.remove(archive)
    if !download(fmt.tprintf("%schecksums.sha256", RELEASE_URL), sums_path) { return {}, .DOWNLOAD_FAILED }
    defer os.remove(sums_path)
    sums, read_error := os.read_entire_file(sums_path, context.temp_allocator)
    if read_error != nil { return {}, .DOWNLOAD_FAILED }
    expected: string = FfmpegChecksumOf(string(sums), archive_name)
    actual, hashed := FileSha256(archive, context.temp_allocator)
    if expected == "" || !hashed || actual != expected { return {}, .CHECKSUM_FAILED }

    // the archive has one top folder with bin/ in it; the folder of the cache gets that bin/
    unpacked, _ := os.join_path({dir, "unpack"}, context.temp_allocator)
    os.remove_all(unpacked)
    if os.make_directory_all(unpacked) != nil { return {}, .EXTRACT_FAILED }
    defer os.remove_all(unpacked)
    // on Windows the tar of the system (bsdtar) reads zip files, the tar of Git for Windows (first in PATH there) does not
    tar: string = "C:\\Windows\\System32\\tar.exe" when ODIN_OS == .Windows else "tar"
    state, _, _, run_error := pcap.Exec({command = {tar, "-xf", archive, "-C", unpacked, "--strip-components=1"}}, context.temp_allocator)
    if run_error != nil || state.exit_code != 0 { return {}, .EXTRACT_FAILED }
    from_bin, _ := os.join_path({unpacked, "bin"}, context.temp_allocator)
    to_bin, _ := os.join_path({dir, "bin"}, context.temp_allocator)
    os.remove_all(to_bin)
    if os.rename(from_bin, to_bin) != nil { return {}, .EXTRACT_FAILED }
    cached: string = FfmpegCachedPath(dir, context.temp_allocator)
    if !FfmpegWorks(cached) { return {}, .EXTRACT_FAILED }
    return {path = strings.clone(cached, allocator), downloaded = true}, .NONE
}

// The hash a `checksums.sha256` file lists for a file ("<hash>  <name>" lines, a "*" may stand before the name), "" when it is not listed
FfmpegChecksumOf :: proc(sums, name: string) -> string {
    rest: string = sums
    for line in strings.split_lines_iterator(&rest) {
        fields: []string = strings.fields(line, context.temp_allocator)
        if len(fields) == 2 && strings.trim_prefix(fields[1], "*") == name { return strings.to_lower(fields[0], context.temp_allocator) }
    }
    return ""
}

// The SHA-256 of a file as lower case hex, read in pieces (the archive is large)
FileSha256 :: proc(path: string, allocator := context.allocator) -> (hex: string, ok: bool) {
    file, open_error := os.open(path)
    if open_error != nil { return "", false }
    defer os.close(file)
    ctx: sha2.Context_256
    sha2.init_256(&ctx)
    piece: [64 * 1024]u8
    for {
        count, read_error := os.read(file, piece[:])
        if count > 0 { sha2.update(&ctx, piece[:count]) }
        if read_error != nil || count <= 0 { break }
    }
    digest: [sha2.DIGEST_SIZE_256]u8
    sha2.final(&ctx, digest[:])
    builder: strings.Builder
    strings.builder_init(&builder, allocator)
    for byte in digest { fmt.sbprintf(&builder, "%02x", byte) }
    return strings.to_string(builder), true
}

// --- video files: names, frame rate, the encoder arguments (shared by the programs that cut a video into frames and put the result together) ---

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
FfprobeOf :: proc(ffmpeg: string) -> string {
    if ffmpeg == "ffmpeg" { return "ffprobe" }
    name: string = "ffprobe.exe" when ODIN_OS == .Windows else "ffprobe"
    slash: int = max(strings.last_index_byte(ffmpeg, '/'), strings.last_index_byte(ffmpeg, '\\'))
    if slash < 0 { return name }
    return fmt.tprintf("%s%s", ffmpeg[:slash + 1], name)
}

// The arguments that encode the frames of PNG files (and the sound of the input) as the file `output`, by its suffix
EncodeArguments :: proc(ffmpeg, frames_pattern, input, output: string, fps: f64, crf: int, allocator := context.temp_allocator) -> []string {
    return EncodeArgumentsFrom(ffmpeg, {"-framerate", fmt.aprintf("%v", fps, allocator = allocator), "-i", frames_pattern}, input, output, crf, allocator)
}

// The same for any picture input: `video_input` holds the arguments that say where the pictures come from (`-f rawvideo -pix_fmt rgba -s 640x480 -framerate 25 -i pipe:0` for frames written to the
// standard input). The sound is taken from `input`.
EncodeArgumentsFrom :: proc(ffmpeg: string, video_input: []string, input, output: string, crf: int, allocator := context.temp_allocator) -> []string {
    args: [dynamic]string
    args.allocator = allocator
    append(&args, ffmpeg, "-y", "-v", "error")
    append(&args, ..video_input)
    lower: string = strings.to_lower(output, allocator)
    if strings.has_suffix(lower, ".gif") {
        append(&args, output)
        return args[:]
    }
    // the sound (when there is one) is taken from the input; yuv420p needs even sizes, the frames may be odd
    append(&args, "-i", input, "-map", "0:v:0", "-map", "1:a:0?", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2")
    if strings.has_suffix(lower, ".webm") {
        append(&args, "-c:v", "libvpx-vp9", "-crf", fmt.aprintf("%d", crf + 12, allocator = allocator), "-b:v", "0", "-c:a", "libopus")
    } else {
        append(&args, "-c:v", "libx264", "-crf", fmt.aprintf("%d", crf, allocator = allocator), "-pix_fmt", "yuv420p", "-c:a", "aac")
    }
    append(&args, "-shortest", output)
    return args[:]
}

// A pipe of `os.pipe` can be inherited by every child on Windows, both ends: the end that stays with us must not go into the child that gets the other end, or the child never sees the end of
// its input (the pipe stays open through its own copy). Call it for the end this program keeps, before starting the child.
PipeKeepOurEnd :: proc(end: ^os.File) {
    when ODIN_OS == .Windows { pipeNotInherited(end) }
}

// What ffprobe says about the first video stream: the size, the rate and the number of packets (about the number of frames). A zero is a value that was not given.
VideoInfo :: struct {
    width, height: int,
    fps: f64,
    frames: int,
}

FfprobeVideo :: proc(ffmpeg, path: string) -> (info: VideoInfo, ok: bool) {
    state, out, _, error := pcap.Exec({command = {FfprobeOf(ffmpeg), "-v", "error", "-count_packets", "-select_streams", "v:0", "-show_entries", "stream=width,height,r_frame_rate,nb_read_packets", "-of", "default=nw=1", path}}, context.temp_allocator)
    if error != nil || state.exit_code != 0 { return {}, false }
    return ParseVideoInfo(string(out))
}

// The `key=value` lines of ffprobe
ParseVideoInfo :: proc(text: string) -> (info: VideoInfo, ok: bool) {
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        equals: int = strings.index_byte(line, '=')
        if equals < 0 { continue }
        key, value: string = line[:equals], strings.trim_space(line[equals + 1:])
        switch key {
        case "width": info.width, _ = strconv.parse_int(value)
        case "height": info.height, _ = strconv.parse_int(value)
        case "r_frame_rate": info.fps = ParseFrameRate(value)
        case "nb_read_packets": info.frames, _ = strconv.parse_int(value)
        }
    }
    return info, info.width > 0 && info.height > 0
}

@(private)
download :: proc(url, to: string) -> bool {
    // -f: an HTTP error is a failure, -L: GitHub redirects, retry: a flaky connection
    state, _, _, error := pcap.Exec({command = {"curl", "-fL", "--retry", "3", "-sS", "-o", to, url}}, context.temp_allocator)
    return error == nil && state.exit_code == 0
}

// -----------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_checksum_of_a_name_is_read_from_the_list :: proc(t: ^testing.T) {
    sums: string = "ABCD1234  ffmpeg-a.zip\n99ff *ffmpeg-b.tar.xz\r\nnot a line\n"
    testing.expect_value(t, FfmpegChecksumOf(sums, "ffmpeg-a.zip"), "abcd1234")
    testing.expect_value(t, FfmpegChecksumOf(sums, "ffmpeg-b.tar.xz"), "99ff")
    testing.expect_value(t, FfmpegChecksumOf(sums, "ffmpeg-c.zip"), "")
}

@(test)
test_a_file_hashes_to_the_known_sha256 :: proc(t: ^testing.T) {
    path: string = "ffmpeg_setup_hash_test.txt"
    testing.expect(t, os.write_entire_file(path, "abc") == nil)
    defer os.remove(path)
    hex, ok := FileSha256(path, context.temp_allocator)
    testing.expect(t, ok)
    testing.expect_value(t, hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}

@(test)
test_the_cache_folder_can_be_given_and_holds_the_program_in_bin :: proc(t: ^testing.T) {
    dir, ok := FfmpegCacheDir("some/cache", context.temp_allocator)
    testing.expect(t, ok)
    testing.expect_value(t, dir, "some/cache")
    testing.expect(t, strings.has_suffix(FfmpegCachedPath(dir, context.temp_allocator), "ffmpeg.exe" if ODIN_OS == .Windows else "ffmpeg"))
    default_dir, default_ok := FfmpegCacheDir("", context.temp_allocator)
    testing.expect(t, default_ok && strings.has_suffix(default_dir, "ffmpeg"))
}

// The real download, only when asked for (it needs the network and 100 MB): `odin test ffmpeg_setup -define:FFMPEG_SETUP_DOWNLOAD=true`; the cache of the test is a folder of its own, deleted after
FFMPEG_SETUP_DOWNLOAD :: #config(FFMPEG_SETUP_DOWNLOAD, false)

@(test)
test_a_missing_ffmpeg_is_downloaded_checked_and_started :: proc(t: ^testing.T) {
    when FFMPEG_SETUP_DOWNLOAD {
        dir: string = "ffmpeg_setup_download_test"
        os.remove_all(dir)
        defer os.remove_all(dir)
        ffmpeg, error := FfmpegDownload(dir, context.temp_allocator)
        testing.expect_value(t, error, Error.NONE)
        testing.expect(t, ffmpeg.downloaded && FfmpegWorks(ffmpeg.path))
        again, found := FfmpegFind(dir, context.temp_allocator)
        testing.expect(t, found && again.path != "")
    }
}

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
    testing.expect_value(t, FfprobeOf("ffmpeg"), "ffprobe")
    testing.expect(t, strings.has_prefix(FfprobeOf("C:/cache/bin/ffmpeg.exe"), "C:/cache/bin/ffprobe"))
}

@(private = "file")
slice_has :: proc(items: []string, wanted: string) -> bool {
    for item in items { if item == wanted { return true } }
    return false
}

@(test)
test_the_lines_of_ffprobe_are_read :: proc(t: ^testing.T) {
    info, ok := ParseVideoInfo("width=1280\nheight=720\nr_frame_rate=30000/1001\nnb_read_packets=240\n")
    testing.expect(t, ok && info.width == 1280 && info.height == 720 && info.frames == 240 && abs(info.fps - 29.97) < 0.01)
    _, bad := ParseVideoInfo("nothing here")
    testing.expect(t, !bad)
}
