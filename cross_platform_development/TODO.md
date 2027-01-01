# cross_platform_development TODO

## Android phone
- [ ] (high) Device checks for the packages that have a device facility but no `test_device_` test yet: `peer_to_peer` (sockets, the network of the phone), `make_directories` (file system), `timed_wait` (clock resolution, sleeping), `thread_lanes` and `scratch_memory` (threads, alignment), `noise`/`game_math` (float results bit for bit), `binary_serialization` (endianness, alignment), `rendering` and the window demos (GL limits, shader compile, texture formats). Each pins a value made on x86 and the phone must give it.
- [x] (medium) A demo start that checks the picture: done 2027-01-01 (screenshot of the phone display at 5, 8, 11 s, fails under 2 colours).

Every task about the phone is in this list (written down 2026-12-31, most valuable first). Done so far: unit tests, demo scripts (raylib, Karl2D) and a start-and-draw check of every web demo page in Firefox, with a stored ink share and an 8 x 8 cell mask per page (`demo_kit/tool/web/phone_pages.txt`).

- [x] (high) Play the demo scripts in the phone's Firefox (`demo_kit/tool/web -- <lib> --phone --scripts`, `AndroidPageScripts`, 2026-12-31). Run 2026-12-31 over all 45 pages: 39 pass, 6 fail (the next six tasks); a page that plays its scripts needs `FIREFOX_SCRIPTS_START_MS` and the log flag (`log_done`) apart from `state`, since two pages end their scripts in 4 to 9 frames. Left: run it from `tool/test --android`.
- [x] Phone, WebGL: the shaders of `box3d_physics` and `spatial/impostor` now link and compile on the phone's Mali (the driver gives no link log: the program was taken apart by replacing parts of its text; array constructors and a branch that assigns the flipped row broke it), both pages pass their scripts.
- [x] Phone, WebGL: `particles/particles_gpu_3d`, `gaussian_splats` and `rendering` pass: the phone's Firefox has no OES_texture_float_linear (float textures read through a linear sampler were incomplete: sky atlas, AO depth), the fork now reads them nearest; the Scene demo's cube program links with the lights head as a uniform.
- [x] (medium) Phone: `reports` failed "what is typed in the filter field is the filter": the script clicked a fixed pixel that is no field on the phone's page size; it focuses the field by id now.
- [x] (medium) A pixel ratio cap for heavy 3D pages on the phone: `WebBuildConfig.max_pixel_ratio` (the page template caps `devicePixelRatio` before the runtime reads it; `?dpr=` in the address overrides) and the table `PIXEL_RATIO_CAPS` of `demo_kit/tool/web`; `box3d_physics` went from 550 to 150 ms a frame on the phone (canvas 540 x 924). Pages that are not fill rate bound stay as they are. A real render scale inside `rendering` (a target at a fraction, shown scaled: also for desktop windows at a high ratio) is not needed now.
- [ ] (low) `gaussian_splats` starts on the CPU reference (860 ms per frame on the phone, in wasm); a web page could start with the graphics card switch on.
- [x] (medium) A frame time baseline per web page: `phone_pages.txt` stores it, `--phone` fails a page that needs 1.5 times it plus 4 ms.
- [x] (medium) A swipe drags the square of `drag_drop` on the phone (found by colour, checked by how far it moved).
- [ ] (medium) More touch tests on pages with a scroll, a slider or a map (`immediate_ui`, `file_browser`, `tilemap`): they need a place the picture tells, as the menu and the green square have; or the page reports what it received. Pinches are out of reach without root (one finger only through `input`).
- [ ] (medium) The phone as a second network for peer to peer tests: a page on the computer and one in the phone's Firefox over Wi-Fi (WebRTC, `peer_to_peer`). Needs a rendezvous server both can reach.
- [x] (medium) Faster phone test runs: the ARM64 test builds are kept by a hash of their sources (`build_cache.odin`); the line of each package says where the time went.
- [x] (medium) Demo scripts that passed and whose demo and files did not change are not played again (`--again` forces it).
- [ ] (medium) Faster phone test runs, the rest: every package still pays about 2 s to copy and 2 s to start a run over ssh and `grun`: run several packages in one ssh session; the web page step of each demo (Firefox) is played every time too.
- [ ] (low) Set up a second phone from nothing, to prove the setup steps and the docs (only one phone has been through them).
- [ ] (later) A hardware GPU path for the demos (they draw with software OpenGL, so 3D scripts are slow): Mesa has no driver for this phone's Mali and Odin has no Android app target. Large and uncertain.
- [ ] (low) The first run screens of Firefox are closed by `AndroidFirefoxFirstRun` (known words, else the lowest wide button): tried in English only; try a phone set to another language.
