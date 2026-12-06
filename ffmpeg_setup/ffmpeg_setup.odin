#+build !js
// Finds ffmpeg, or downloads it once into a per user cache folder (never into a repository), so programs that need it work on a fresh computer.
// Order: the environment variable FFMPEG (a full path), then `ffmpeg` in PATH, then the cache; only when all fail `FfmpegEnsure` downloads.
package ffmpeg_setup

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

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
    state, _, _, error := os.process_exec({command = {path, "-version"}}, context.temp_allocator)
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
    state, _, _, run_error := os.process_exec({command = {tar, "-xf", archive, "-C", unpacked, "--strip-components=1"}}, context.temp_allocator)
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

@(private)
download :: proc(url, to: string) -> bool {
    // -f: an HTTP error is a failure, -L: GitHub redirects, retry: a flaky connection
    state, _, _, error := os.process_exec({command = {"curl", "-fL", "--retry", "3", "-sS", "-o", to, url}}, context.temp_allocator)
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
