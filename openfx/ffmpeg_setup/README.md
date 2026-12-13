# ffmpeg_setup

## Build and run

Run from this folder (`cd openfx/ffmpeg_setup`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet  # tests
```

Finds ffmpeg for programs that need it (video input and output of the NTSC post processing app), or downloads it once, so the repository never carries a 100 MB binary.

```odin
ffmpeg, error := ffmpeg_setup.FfmpegEnsure()      // finds it or downloads it
if error != .NONE { ... }
os.process_exec({command = {ffmpeg.path, "-i", "in.mp4", ...}}, ...)
```

Order of the search (`FfmpegFind`, nothing is downloaded):
1. the environment variable `FFMPEG` (a full path of the program to use),
2. `ffmpeg` in PATH,
3. the cache folder: `<user cache>/odin_utilities/ffmpeg` (`%LOCALAPPDATA%` on Windows, `~/.cache` on Linux), `bin/ffmpeg` in it.

`FfmpegDownload` (and `FfmpegEnsure` when the search found nothing) takes the static GPL build of the [BtbN releases](https://github.com/BtbN/FFmpeg-Builds) for Windows x64, Linux x64 and Linux arm64 with `curl`, checks the SHA-256 against `checksums.sha256` of the release, unpacks it with `tar` and puts `ffmpeg` and `ffprobe` in the cache `bin/`. A file that does not match is deleted. macOS has no build there: `FfmpegEnsure` answers `.UNSUPPORTED_PLATFORM`, install it with `brew install ffmpeg` (it is then found in PATH).

| | |
|---|---|
| `FfmpegFind(cache_dir = "")` | the program, without downloading |
| `FfmpegEnsure(cache_dir = "")` | find, else download |
| `FfmpegDownload(cache_dir = "")` | download without looking in PATH |
| `FfmpegCacheDir`, `FfmpegCachedPath` | where it lives |
| `FfmpegChecksumOf`, `FileSha256` | the check, usable alone |

The real download is a test that is off by default: `odin test . -define:FFMPEG_SETUP_DOWNLOAD=true` (network, about 15 s).
