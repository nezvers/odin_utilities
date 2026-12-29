# make_directories: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the use is in README.md.

- One proc, `DirsMake`, in place of `os.make_directory_all` wherever a program may run on an Android phone (Termux): there the standard one answers Permission_Denied because it opens `/` and each folder (`cross_platform_development/AGENTS.md`). Private copies of this proc in `peer_to_peer`, `openid_connect` and tests were replaced by it, and the server and session of `spacetimedb` use it; about 90 other calls of `os.make_directory_all` remain (`grep -rn "os.make_directory_all(" --include=*.odin`) and move over when their library is tried on the phone (`odin run tool/test -- --android <package>`).
- Builds for the web too (`js_wasm32`, where `core:os` is a stub), so a web capable library can call it; only the test is `#+build !js` (`dirs_test.odin`).
