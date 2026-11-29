# browser_extension: notes for agents

What is not obvious from the code of this library. The rules that hold for every library, the commands and the map of the libraries are in [../AGENTS.md](../AGENTS.md); the user facing description is in README.md (per browser install steps and verified browsers are there).

Browser extensions written in Odin (`js_wasm32`) for Chrome/Opera/Edge (`chromium` build, MV3 service worker) and Firefox (MV3 event page). The service worker needs `window` aliased for odin.js.

## Files
- `browser_extension.odin`: `ExtensionConfig`, `ExtensionManifest`, `ExtensionBuild` (generated entry, main.wasm, unpacked folders, zip/xpi); build side, `#+build !js`, tests at the bottom.
- `install.odin` `ExtensionInstall`: Chromium `--load-extension` in a profile of its own; writes a per user registry value on Windows. `firefox_remote.odin`: installTemporaryAddon over the remote debugging protocol.
- `release.odin` `ExtensionRelease` (`--release`): main profile; Chromium family from a stable copy in `%LOCALAPPDATA%/<name>` that the user loads unpacked once; Firefox signed unlisted via `web-ext sign` (needs WEB_EXT_API_KEY/SECRET).
- `runtime/runtime.odin` (Odin side: `Log`, `SetBadge`, `ReplyPrint`), `templates/` (background.js, extension.js, popup, content script, entry template), `native_host.odin` (registers the native messaging helper).
- `demo/` + `demo/tool`: run from the library folder `odin run demo/tool -- all [--install]`. `.vscode/` has build, install tasks and launch configs.

## Source package contract
- `init`, `on_load(state)`, `on_message(message, reply: []u8) -> int`; messages go through fixed buffers owned by the generated entry; `runtime.SaveState` keeps state in browser storage.
- `ExtensionConfig.options` makes a web_build package (Karl2D or a demo_kit demo) the options page; `content_script_file` sets the content script.

## youtube_shorts (full example)
- Logic in `shorts.odin` (background, page, tests); options page on raylib and Karl2D; `youtube_content.js`. Verified with mock pages, not live YouTube (its README).
- Download button: yt-dlp/youtube-dl through a native messaging helper (`youtube_shorts/native` logic + `native_host` program); a background reply `native:<text>` goes to the helper.
- `youtube_shorts/options_drive` opens the built options page as an extension page in Edge with `browser_drive` (`DriverConfig.extension`, `DriverExtensionId`), clicks the toggles and reads what the background keeps with the same `get` message: `odin run youtube_shorts/tool -- edge --drive edge [--no-build] [--screenshots <folder>]` from this folder (`tool/test --browser` runs it). Chrome (158) and Edge both load the extension with `Extensions.loadUnpacked` (browser_drive); a Firefox extension page has a random moz-extension address, so it is not driven yet. `templates/options_run.js` cancels the Tab keydown (Karl2D does not): Chrome otherwise moved the browser focus out of the canvas on Shift+Tab, and the ui saw a wrong Tab.
- `youtube_shorts/content_drive` runs the content script on a mock short in Chrome and Edge (`odin run youtube_shorts/tool -- chrome --drive chrome --content [--no-build]`): a page served from 127.0.0.1, a copy of the chromium build whose manifest matches `http://127.0.0.1/` and whose `content.js` tells the background the youtube.com address of the page (youtube.com is HSTS preloaded: http:// to it becomes https:// and the mock has no certificate; the build must keep `ask("url:" + href)` in the content script, the check says so when it does not). The real Odin background answers; the check waits for the floating bar (the mock has no player, so no place for the buttons), clicks Save and waits for the label "Saved", and wants no console errors. Also: the setting `redirect` is turned on from a page of the extension (`chrome.runtime.sendMessage("set:redirect=1")` on its options page) and the short must be redirected to its watch address (the copy of `content.js` records the target in `data-redirected-to` of the page instead of leaving, a content script has its own JS world so only the DOM is shared). Not covered: Download, a watch page, the buttons in YouTube's own markup.
- `templates/options_run.js` sets `window.odinStarted` like web_build's index.html (after the first frame), so drivers wait for it instead of a fixed time.
- `youtube_shorts/golden/options_start.png` and `options_changed.png` are the options page at the start and with two toggles changed (1% of the pixels may differ; a toggle changes about 3%). After an intended look change: `odin run youtube_shorts/tool -- edge --drive edge --update-golden` from this folder, look at both pictures, commit them. Made with Edge; Chrome draws the same page within the 1% share.
