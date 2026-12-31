# web_file_server: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md.

- `web_serve.odin` (`Server*` procs: static GET/HEAD file server over `core:net`, fixed buffers, polled connections, `ResolvePath` refuses traversal; tests at the bottom use real loopback sockets), `tool/` (`odin run web_file_server/tool -- <dir> --open`). `Range: bytes=a-b`, `a-` and `-n` get 206 with `Content-Range`, a start behind the end 416 (`RangeParse`, test `test_serves_byte_ranges`): a page that streams a big file asks for pieces. No raylib/karl2d demo: nothing is drawn, the tool serves the web_build demo.
- `ServerConfig.on_request` (since 2026-12-31): called with the target of every answered request, so a page reports to its test by a request (`cross_platform_development/android_browser.odin`: the page loaded in Firefox on the phone asks for `/ODIN_PAGE_CHECK?started`). It runs on the server's thread: write the result atomically.
