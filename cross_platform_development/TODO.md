# cross_platform_development TODO

## Android phone

Every task about the phone is in this list (written down 2026-12-31, most valuable first). Done so far: unit tests, demo scripts (raylib, Karl2D) and a start-and-draw check of every web demo page in Firefox, with a stored ink share and an 8 x 8 cell mask per page (`demo_kit/tool/web/phone_pages.txt`).

- [x] (high) Play the demo scripts in the phone's Firefox (`demo_kit/tool/web -- <lib> --phone --scripts`, `AndroidPageScripts`, 2026-12-31). Run 2026-12-31 over all 45 pages: 39 pass, 6 fail (the next six tasks); a page that plays its scripts needs `FIREFOX_SCRIPTS_START_MS` and the log flag (`log_done`) apart from `state`, since two pages end their scripts in 4 to 9 frames. Left: run it from `tool/test --android`.
- [x] Phone, WebGL: the shaders of `box3d_physics` and `spatial/impostor` now link and compile on the phone's Mali (the driver gives no link log: the program was taken apart by replacing parts of its text; array constructors and a branch that assigns the flipped row broke it), both pages pass their scripts.
- [ ] (high) Phone, WebGL: `particles/particles_gpu_3d` (soft fade by the scene drawer's linear depth), `gaussian_splats` (agree with the CPU reference, soft fade) and `rendering` (sky light bluer, ambient occlusion) still fail: their shaders compile, the checks that need the depth prepass or the float targets fail. First look at which float render target formats the phone's Firefox allows (EXT_color_buffer_float) and what the layer does without.
- [ ] (medium) Phone: `reports` fails "what is typed in the filter field is the filter" (script typing into a text field in Firefox for Android).
- [ ] (medium) A frame time baseline per web page. The phone is the weakest machine, so it is where a slowdown shows first: the page reports its average frame time, the baseline file stores it next to the ink share, a big slowdown fails. Needs a stable measure (the phone's clock speed varies).
- [ ] (medium) More touch tests: the demo menu is tapped now (`--touch`, `android_touch.odin`); swipes (scroll, drag a slider, pan a map) and pinches on the widgets of the demos themselves (`immediate_ui`, `file_browser`, `tilemap`) are not. They need a place the picture tells, as the menu has by its color; or the page reports what it received. Likely findings: hit sizes, scrolling.
- [ ] (medium) The phone as a second network for peer to peer tests: a page on the computer and one in the phone's Firefox over Wi-Fi (WebRTC, `peer_to_peer`). Needs a rendezvous server both can reach.
- [ ] (medium) Faster phone test runs: a full run is about 35 minutes of unit tests and about 3 hours of demos. Cache the ARM64 builds by source hash and skip what did not change.
- [ ] (low) Set up a second phone from nothing, to prove the setup steps and the docs (only one phone has been through them).
- [ ] (later) A hardware GPU path for the demos (they draw with software OpenGL, so 3D scripts are slow): Mesa has no driver for this phone's Mali and Odin has no Android app target. Large and uncertain.
- [ ] (low) The first run screens of Firefox are closed by `AndroidFirefoxFirstRun` (known words, else the lowest wide button): tried in English only; try a phone set to another language.
