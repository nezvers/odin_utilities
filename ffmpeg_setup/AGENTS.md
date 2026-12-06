# ffmpeg_setup: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the use is in README.md.

- Nothing here ever lands in a repository: the cache is the per user folder (`os.user_cache_dir`). Programs call `FfmpegEnsure` at the start of a video job, never at build time.
- The download uses `curl` and `tar` (no HTTP client with TLS in `core`). On Windows `tar` is `C:\Windows\System32\tar.exe` on purpose: Git for Windows has a GNU tar first in PATH that cannot read zip files.
- The test of the real download is behind `-define:FFMPEG_SETUP_DOWNLOAD=true` so that `tool/test` and CI stay offline and fast; run it when the release layout (archive names, `bin/` folder, `checksums.sha256`) may have changed. Verified 2026-12-06 on Windows (15 s).
- No macOS build in the releases used: do not add an unchecked binary source for it, say `brew install ffmpeg`.
- `#+build !js`: it starts processes.
