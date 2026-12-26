# odin_utilities
 Collection of Odin utility libraries for game and app development.    
 Libraries are bite sized and data only and avoiding allocations if possible.    
 Each one comes with demo example and if needed glue code at least for Raylib.    

## Coding agents
`AGENTS.md` has the layout and style rules; `.claude/skills/` has the memory management strategy these libraries follow. Claude Code picks both up from a clone with nothing to install.

## Build and check (run in this folder, for a quick check of the whole repository)

Every command below runs from `odin_utilities`. To work on one library `cd` into its folder instead: its README starts with the build commands for that folder.

```sh
odin run tool/setup                      # once on a fresh clone: the Karl2D checkout, on Linux also the libraries and tools the demos need (install clang first: Odin links with it)
odin run tool/steam                      # Steam Deck: builds the demos and adds them to Steam as non-Steam games (`-- --start <library>` starts one)
odin run tool/test                       # tests of the packages with uncommitted changes and of what imports them
odin run tool/test -- --all              # every package (ends with "all N packages passed")
odin run tool/test -- <lib> <lib>/demo_common   # chosen packages
odin run tool/test -- --cross --all      # compile check for linux_amd64 and darwin_arm64
odin run tool/test -- --browser          # also the checks that need a browser
odin run tool/test -- --check-goldens    # stored pictures against the current look
odin check <lib>/demo_raylib -strict-style -vet     # one demo on raylib
odin check <lib>/demo_karl2d -strict-style -vet     # the same on Karl2D
odin run <lib>/demo_raylib               # run a demo (the list below has one per library)
odin run tool/todo                       # what is left to do
odin run tool/ci                         # the newest GitHub workflow runs
```

[app_state]: ## "Simple showcase how to manage multi state application. Uses struct with callback functions."
[atlas_packer]: ## "Runtime 2D asset packing"
[save_file]: ## "Simple save file system to store structs as POD or byte array"
[task]: ## "Functionality for system automatization, like custom project build system. Clone, extract archive, download files, call processes"
[tilemap]: ## "Purely data driven Tile map system, with capability and demo to create in-game level editors."
[fps_controller]: ## "Camera rotation, camera animation, strafe jump velocity"
[input]: ## "Helper functions for rebinding and gamepad axis as buttons functionality"
[reports]: ## "Reports of measurements, checks and findings (benchmarks, test runs, budgets, reviews): build or import them, save as JSON, read as Markdown, text, XML or a short digest, compare two, show them with the ui library. Command line for scripts and agents."

- ✅ 3D models (glTF/GLB, skinning, raylib) `odin run gltf_models/demo_raylib`
- ✅ [App state][app_state] `odin run state_machine/demo_raylib`
- ✅ Grid pathfinding (A*) `odin run spatial/grid_pathfinding/demo_raylib`
- ✅ Marching squares (outline and fill of a scalar field) `odin run spatial/marching_squares/demo_raylib`
- ✅ Isosurface 3D (editable 3D terrain) `odin run spatial/isosurface3d/demo_raylib`
    - ✅ grid 2D (4-way Manhattan, 8-way Euclidian)
- ✅ [Atlas Packer][atlas_packer] `odin run atlas_packer/demo_raylib -out:atlas_packer/demo.exe`
- ✅ Box2d Odin `odin run box2d_physics/demo_raylib`
- ✅ Box3d Odin `odin run box3d_physics/demo_raylib`
- ✅ rendering: the pieces for drawing meshes (mesh types, test meshes, textures with mipmaps, orbit camera, CPU rasterizer with normal maps, GPU renderers for raylib and Karl2D with sun shadows, the shared shadow fit, a demo that compares them) `cd rendering && odin test software`
- ✅ meshoptimizer: bindings, command line tool and a model viewer `odin run meshoptimizer/demo_raylib`
- ✅ Game math `odin run game_math/demo_raylib`
- ✅ Noise `odin run noise/demo_raylib`
    - ❎ cool math (lerps, vectors, jump arcs)
    - ✅ springs
    - ✅ FABRIK inverse kinematics
    - ✅ viewport scaling
- ✅ Drag'n'Drop `odin run drag_drop/demo_raylib`
- ✅ [FPS Controller][fps_controller] `odin run first_person_controller/demo_raylib -out:fps_controller/demo.exe`
- ✅ Geometry3D `odin run spatial/geometry3d/demo_raylib`
- ✅ Octree `odin run spatial/octree/demo_raylib`
- ✅ Grid collision 3D `odin run spatial/grid_collision3d/demo_raylib`
- ✅ BSP 2D `odin run spatial/bsp2d/demo_raylib`
- ✅ BSP 3D `odin run spatial/bsp3d/demo_raylib`
- ✅ CSG 3D `odin run spatial/csg3d/demo_raylib`
- ✅ Heightmap (biomes from noise) `odin run spatial/heightmap/demo_raylib`
- ✅ Terrain level of detail (merged chunks, stitched edges) `odin run spatial/terrain_lod/demo_raylib`
- ✅ Foliage (plants from a hash per cell, levels, brush, budgeted culling) `odin run spatial/foliage/demo_raylib`
- ✅ Impostor (far plants as baked octahedral cards, blend of three views) `odin run spatial/impostor/demo_raylib`
- ✅ Gaussian splats (`.splat`, trainer `.ply` and SPZ readers, projection, sort, chunks with level of detail, streaming from a chunk file, spherical harmonics, GPU draws for raylib and Karl2D) `odin run gaussian_splats/demo_raylib`
- ✅ Navmesh (bake a heightmap, path between clicks) `odin run spatial/navmesh/demo_raylib`
- ❎ Geometry2D `odin run spatial/geometry2d/demo_raylib`
    - ✅ shapes [point, line, circle, rectangle, triangle, ray]
    - ✅ overlap
    - ✅ contains
    - ✅ intersect
    - ❎ closest
    - ❎ project
    - ❎ envelope
- ✅ Icons (the Lucide set as a font, built in Odin from the SVG sprite; SVG path data, stroke to outline, TrueType writer) `odin test icon_font`, `odin run icon_font/tool/build`
- ✅ [Input][input] `odin run input_binding/demo_raylib`
- ✅ Localization `odin run localization/demo_raylib -out:localization/demo.exe`
- ✅ MicMeter `odin run microphone_meter/demo_karl2d`
- ✅ Microui (raylib, karl2d) `odin run microui_glue/demo_raylib`
- ✅ Particles (CPU 2D, and GPU 3D: one draw call per system) `odin run particles/particles_gpu_3d/demo_raylib -out:particles/particles_gpu_3d/demo.exe`
- ✅ [Save file][save_file] `odin run save_file/demo_raylib`
- ✅ Sound Effect `odin run sound_effects/demo_raylib -out:sound_effects/demo.exe`
- ✅ Sprite `odin run sprite_animation/demo_raylib -out:sprite/demo.exe`
- ✅ [Task][task] `odin run project_automation/demo`
    - Call process with arguments
    - Download file
    - Extract TAR & ZIP
    - Clone git repository
- ✅ [Tilemap][tilemap] `odin run tilemap/demo_raylib -out:tilemap/demo.exe`
- ✅ Timer `odin run timer/demo_raylib -out:timer/demo.exe`

## More libraries (commands from this folder)
- ✅ Fake LAN (play LAN games over the internet, forwards the game ports over p2p) `odin run virtual_lan/demo_raylib`
- ✅ File browser (open/save dialog, desktop and web) `odin run file_browser/demo_raylib`
- ✅ Font (vector fonts from outlines) `odin run vector_font/demo_raylib`
- ✅ Grid collision 2D `odin run spatial/grid_collision2d/demo_raylib`
- ✅ Hot reload `odin run hot_reload/demo_raylib`
- ✅ OpenFX (video effect plug-ins, NTSC) `odin run openfx/demo_raylib`
- ✅ Quadtree `odin run spatial/quadtree/demo_raylib`
- ✅ Reports `odin run reports/demo_raylib`
- ✅ Scene `odin run scene_prefabs/demo_karl2d`
- ✅ Signal `odin run event_signals/demo_raylib`
- ✅ Tween `odin run property_tween/demo_raylib`
- ✅ Web build `odin run web_build/demo_raylib`
- ✅ Libraries without a window, tested with `odin test <lib>`: `ai_messaging`, `browser_automation`, `browser_extension`, `cross_platform_development`, `demo_kit`, `openid_connect` (and its `blake3_hash`), `peer_to_peer`, `scratch_memory`, `binary_serialization`, `simd_dispatch`, `spacetimedb`, `thread_lanes`, `terminal_ui` (terminal user interface for cmd, PowerShell and POSIX terminals), `unicode_data`, `timed_wait`, `web_file_server`; `godot_extension` builds with `odin check godot_extension -no-entry-point`
