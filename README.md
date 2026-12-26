# odin_utilities
 Collection of Odin utility libraries for game and app development.    
 Libraries are bite sized and data only and avoiding allocations if possible.    
 Each one comes with demo example and if needed glue code at least for Raylib.    

## Overview
### As a picture
[![Map of the libraries by what you want to make: 3D and 2D games, gameplay, worlds, UI and text, terminal, online, web, plug-ins, dev tools and low level, with pictures of the demos](assets/overview/overview.webp)](assets/overview/overview.webp)

### As a diagram
Left: what you want to make. Middle: the libraries for it, one folder each. Right: where it runs.

```mermaid
---
config:
  flowchart:
    wrappingWidth: 480
    nodeSpacing: 12
    rankSpacing: 32
---
flowchart LR
    G2["<b>2D games</b>"] --> G2L["tilemap · sprite_animation · atlas_packer<br/>box2d_physics · particles"]
    G3["<b>3D games</b>"] --> G3L["rendering · gltf_models · gaussian_splats<br/>meshoptimizer · box3d_physics<br/>first_person_controller"]
    GW["<b>Worlds</b>"] --> GWL["noise · spatial (collision, trees, navmesh,<br/>pathfinding, terrain, foliage, BSP, CSG)"]
    GP["<b>Gameplay</b>"] --> GPL["state_machine · scene_prefabs · event_signals<br/>property_tween · timer · game_math<br/>input_binding · save_file · localization<br/>sound_effects · microphone_meter"]
    UI["<b>UI and text</b>"] --> UIL["immediate_ui · microui_glue · file_browser<br/>drag_drop · vector_font · icon_font<br/>unicode_data"]
    NET["<b>Online</b>"] --> NETL["peer_to_peer · virtual_lan · freenet<br/>spacetimedb · openid_connect · ai_messaging"]
    WEB["<b>Web</b>"] --> WEBL["web_build · web_file_server<br/>browser_extension · browser_automation"]
    TERM["<b>Terminal</b>"] --> TERML["terminal_ui · virtual_terminal<br/>terminal_multiplexer"]
    PLUG["<b>Plug-ins</b>"] --> PLUGL["godot_extension · openfx"]
    DEV["<b>Dev tools</b>"] --> DEVL["hot_reload · project_automation · demo_kit<br/>reports · cross_platform_development"]
    LOW["<b>Low level</b>"] --> LOWL["scratch_memory · thread_lanes · simd_dispatch<br/>timed_wait · binary_serialization"]

    G2L & G3L & GWL & GPL & UIL --> FRAME(["<b>raylib</b> or <b>Karl2D</b><br/>on the desktop,<br/>Karl2D in the browser"])
    NETL --> PEERS(["direct, by relay or<br/>SpacetimeDB server"])
    WEBL --> BROWSER(["Chrome, Edge,<br/>Firefox, Opera"])
    TERML --> CONSOLE(["cmd, PowerShell,<br/>POSIX terminals"])
    PLUGL --> HOST(["Godot 4, Natron,<br/>Nuke, DaVinci Resolve"])
    DEVL & LOWL --> ANY(["any Odin program"])

    classDef game fill:#dbeafe,stroke:#2563eb,color:#0b1f44
    classDef app fill:#dcfce7,stroke:#16a34a,color:#0b2e17
    classDef plug fill:#fef3c7,stroke:#d97706,color:#3b2203
    classDef base fill:#ede9fe,stroke:#7c3aed,color:#23104d
    classDef target fill:#f3f4f6,stroke:#6b7280,color:#111827
    class G2,G2L,G3,G3L,GW,GWL,GP,GPL game
    class UI,UIL,NET,NETL,WEB,WEBL,TERM,TERML app
    class PLUG,PLUGL plug
    class DEV,DEVL,LOW,LOWL base
    class FRAME,PEERS,BROWSER,CONSOLE,HOST,ANY target
```

### In short
- **Take what you need:** a folder is one library; it needs only the libraries it imports.
- **Desktop and browser:** demos run on raylib or Karl2D on the desktop, most of them also in a browser through Karl2D.
- **What each library does** and the command to run it: [Libraries](#libraries).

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

## Libraries
Names that look like links are not links: hover one to read what the library is for (the text is a tooltip; it points nowhere).
Commands run from this folder. A library with a window has a demo, the others are tested with `odin test <lib>`.

[ai_messaging]: ## "A channel where people and AI agents talk to each other directly, with no server: text, files and whole folders."
[app_state]: ## "Simple showcase how to manage multi state application. Uses struct with callback functions."
[atlas_packer]: ## "Runtime 2D asset packing: bake sprites, tiles and fonts into one texture."
[binary_serialization]: ## "Binary files for level editors and saves: a small writer and reader, chunks and a file frame. Builds for the web."
[box2d_physics]: ## "Helpers and ported samples for Box2D (vendor:box2d), with a debug draw."
[box3d_physics]: ## "Odin bindings for Box3D and all of its samples ported to Odin, in a framework agnostic sample browser."
[browser_automation]: ## "Drive a real browser from Odin: load a page, click, type, read values, take screenshots, collect console errors."
[browser_extension]: ## "Browser extensions whose logic is Odin compiled to wasm: one source for Chrome, Edge, Opera and Firefox."
[cross_platform_development]: ## "Tools to try code on other systems and processors (Linux, ARM64 under QEMU) and on boards without an operating system."
[demo_kit]: ## "Write a demo once and run it on raylib, Karl2D and in the browser, with scripted input for headless tests."
[drag_drop]: ## "Drag and drop of rectangles, with a data driven handler."
[event_signals]: ## "Godot style signals with bound values and fewer parameters, generic over the payload, no allocations."
[file_browser]: ## "Open and save dialog for desktop and web, made of immediate_ui, with filters and remembered folders."
[first_person_controller]: ## "First person movement and camera animation: strafe jumping, head bob, lean, recoil. Framework agnostic."
[freenet]: ## "A client of a local Freenet node and a room of small notes by key, usable as a meeting place for connecting."
[game_math]: ## "Math games keep needing: lerps, vectors, jump arcs, springs, FABRIK inverse kinematics, viewport scaling."
[gaussian_splats]: ## "Gaussian splats: .splat, .ply and SPZ readers, projection, sort, level of detail, streaming and GPU draws."
[gltf_models]: ## "glTF 2.0 / GLB loading, skeletal animation and skinning, with raylib and Karl2D glue."
[godot_extension]: ## "Godot 4 GDExtensions written in Odin without a C++ wrapper."
[grid_pathfinding]: ## "A* on a grid: 4-way Manhattan and 8-way Euclidean."
[hot_reload]: ## "Reload a game DLL while the host executable keeps running."
[icon_font]: ## "The Lucide icon set as a font, built in Odin from the SVG sprite, drawn like letters."
[immediate_ui]: ## "Immediate mode UI for release applications and test tools, with a style callback for every widget."
[input_binding]: ## "Helper functions for rebinding and for reading gamepad axes as buttons."
[localization]: ## "Translation from CSV files with the most used game texts."
[meshoptimizer]: ## "Bindings for meshoptimizer (vertex cache, overdraw, simplification), a command line tool and a model viewer."
[microphone_meter]: ## "Microphone peak meter on miniaudio."
[microui_glue]: ## "Glue for vendor:microui with raylib and Karl2D; all state lives in one struct."
[noise]: ## "Node based noise: a port of FastNoise2 (Perlin, Simplex, Cellular, fractals, blends, domain warps)."
[openfx]: ## "The OpenFX plug-in API in Odin: image effects for video hosts such as Natron, Nuke and DaVinci Resolve."
[openid_connect]: ## "Sign a person in with any OpenID Connect provider, check the token and renew it."
[particles]: ## "Particles and small visual effects: CPU 2D, GPU 2D and GPU 3D pieces, import only the one you need."
[peer_to_peer]: ## "Connect programs over the internet with no server of your own: hole punching, relays, rollback netcode, late join."
[project_automation]: ## "Project automation: call processes, download files, extract TAR and ZIP, clone git repositories."
[property_tween]: ## "Property animation like Godot Tween, without allocations."
[quadtree]: ## "A quadtree for 2D queries of what is near or inside."
[rendering]: ## "The base for drawing meshes: mesh types, textures, camera, lighting, shadows, a CPU rasterizer and GPU renderers for raylib and Karl2D."
[reports]: ## "Reports of measurements, checks and findings: build or import, save as JSON, read as Markdown or text, compare two."
[save_file]: ## "Simple binary save and load of structs as plain data or a byte array."
[scene_prefabs]: ## "Scenes and prefabs as data, with loading that stays out of the way."
[scratch_memory]: ## "Thread local scratch arenas with the conflict rule of the RAD Debugger."
[simd_dispatch]: ## "Which vector instructions this machine runs and which kernel each library may use."
[sound_effects]: ## "Sound effect playback with retrigger timing, so the same sound does not stack louder."
[spacetimedb]: ## "SpacetimeDB from Odin: set it up, run a server, publish modules, connect clients."
[spatial]: ## "Everything that answers what is near, inside or hit in space: geometry, trees, grids, meshes, terrain."
[sprite_animation]: ## "Plays sequential rectangle sections of a texture."
[task]: ## "Functionality for system automatization, like custom project build system. Clone, extract archive, download files, call processes"
[terminal_multiplexer]: ## "The parts of a tmux compatible terminal multiplexer: window layout tree, panes, commands, control mode."
[terminal_ui]: ## "A terminal user interface: a screen of cells, a renderer that writes only changes, keys, mouse, paste and resize events."
[thread_lanes]: ## "SPMD fan out for non realtime work: the same procedure on several lanes, each taking its share."
[tilemap]: ## "Purely data driven Tile map system, with capability and demo to create in-game level editors."
[timed_wait]: ## "Waiting in real time for something on another clock, with a limit that a slower device can stretch."
[timer]: ## "Single and looping timers with callbacks, no allocations."
[unicode_data]: ## "What a text program needs to know about a code point (cell width, class), generated from the Unicode Character Database."
[vector_font]: ## "Vector fonts drawn from their outlines at any size: two GPU methods and an exact CPU rasterizer."
[virtual_lan]: ## "Play LAN co-op games over the internet without a VPN driver: one player hosts, friends join with a pasted code."
[virtual_terminal]: ## "A terminal emulator core: the screen and history of a pseudo terminal drawn into a terminal_ui buffer."
[web_build]: ## "Make a web build (js_wasm32) of a program and load resources so the same code works on desktop and in the browser."
[web_file_server]: ## "A small static file server to try a web build in a browser."

[geometry3d]: ## "3D shapes with overlap, containment and intersection tests."
[octree]: ## "An octree for 3D queries of what is near or inside."
[grid_collision2d]: ## "Collision on a 2D grid of cells."
[grid_collision3d]: ## "Collision on a 3D grid of cells."
[marching_squares]: ## "Outline and fill of a scalar field on a 2D grid."
[isosurface3d]: ## "Meshes from a 3D scalar field: editable terrain."
[bsp2d]: ## "Binary space partition of 2D line segments."
[bsp3d]: ## "Binary space partition of 3D polygons."
[csg3d]: ## "Union, difference and intersection of 3D solids."
[heightmap]: ## "Heightmaps with biomes from noise."
[terrain_lod]: ## "Terrain in merged chunks with stitched edges between levels."
[foliage]: ## "Plants placed from a hash per cell, with levels, brush and budgeted culling."
[impostor]: ## "Far plants as baked octahedral cards, blending three views."
[navmesh]: ## "Bake a navigation mesh from a heightmap and find paths on it."
[geometry2d]: ## "2D shapes (point, line, circle, rectangle, triangle, ray) with overlap, contains and intersect tests."

### With a demo
- ✅ [3D models][gltf_models] (glTF/GLB, skinning, raylib) `odin run gltf_models/demo_raylib`
- ✅ [App state][app_state] `odin run state_machine/demo_raylib`
- ✅ [Atlas Packer][atlas_packer] `odin run atlas_packer/demo_raylib -out:atlas_packer/demo.exe`
- ✅ [Box2d Odin][box2d_physics] `odin run box2d_physics/demo_raylib`
- ✅ [Box3d Odin][box3d_physics] `odin run box3d_physics/demo_raylib`
- ✅ [Drag'n'Drop][drag_drop] `odin run drag_drop/demo_raylib`
- ✅ [Fake LAN][virtual_lan] (play LAN games over the internet, forwards the game ports over p2p) `odin run virtual_lan/demo_raylib`
- ✅ [File browser][file_browser] (open/save dialog, desktop and web) `odin run file_browser/demo_raylib`
- ✅ [Font][vector_font] (vector fonts from outlines) `odin run vector_font/demo_raylib`
- ✅ [FPS Controller][first_person_controller] `odin run first_person_controller/demo_raylib -out:fps_controller/demo.exe`
- ✅ [Game math][game_math] (lerps, vectors, jump arcs, springs, FABRIK inverse kinematics, viewport scaling) `odin run game_math/demo_raylib`
- ✅ [Gaussian splats][gaussian_splats] `odin run gaussian_splats/demo_raylib`
- ✅ [Hot reload][hot_reload] `odin run hot_reload/demo_raylib`
- ✅ [Icons][icon_font] (Lucide set as a font, SVG path data, stroke to outline, TrueType writer) `odin test icon_font`, `odin run icon_font/tool/build`
- ✅ [Immediate UI][immediate_ui] `odin run immediate_ui/demo_raylib`
- ✅ [Input][input_binding] `odin run input_binding/demo_raylib`
- ✅ [Localization][localization] `odin run localization/demo_raylib -out:localization/demo.exe`
- ✅ [Meshoptimizer][meshoptimizer] (bindings, command line tool and a model viewer) `odin run meshoptimizer/demo_raylib`
- ✅ [MicMeter][microphone_meter] `odin run microphone_meter/demo_karl2d`
- ✅ [Microui][microui_glue] (raylib, karl2d) `odin run microui_glue/demo_raylib`
- ✅ [Noise][noise] `odin run noise/demo_raylib`
- ✅ [OpenFX][openfx] (video effect plug-ins, NTSC) `odin run openfx/demo_raylib`
- ✅ [Particles][particles]
    - ✅ CPU 2D `odin run particles/particles_cpu_2d/demo_raylib`
    - ✅ GPU 2D `odin run particles/particles_gpu_2d/demo_raylib`
    - ✅ GPU 3D (one draw call per system) `odin run particles/particles_gpu_3d/demo_raylib -out:particles/particles_gpu_3d/demo.exe`
- ✅ [Rendering][rendering] (mesh types, test meshes, textures with mipmaps, orbit camera, CPU rasterizer with normal maps, GPU renderers for raylib and Karl2D with sun shadows, a demo that compares them) `cd rendering && odin test software`
- ✅ [Reports][reports] `odin run reports/demo_raylib`
- ✅ [Save file][save_file] `odin run save_file/demo_raylib`
- ✅ [Scene][scene_prefabs] `odin run scene_prefabs/demo_karl2d`
- ✅ [Signal][event_signals] `odin run event_signals/demo_raylib`
- ✅ [Sound Effect][sound_effects] `odin run sound_effects/demo_raylib -out:sound_effects/demo.exe`
- ✅ [Sprite][sprite_animation] `odin run sprite_animation/demo_raylib -out:sprite/demo.exe`
- ✅ [Task][task] (call process with arguments, download file, extract TAR and ZIP, clone git repository) `odin run project_automation/demo`
- ✅ [Tilemap][tilemap] `odin run tilemap/demo_raylib -out:tilemap/demo.exe`
- ✅ [Timer][timer] `odin run timer/demo_raylib -out:timer/demo.exe`
- ✅ [Tween][property_tween] `odin run property_tween/demo_raylib`
- ✅ [Web build][web_build] `odin run web_build/demo_raylib`
- ✅ [Spatial][spatial]
    - ✅ [Geometry3D][geometry3d] `odin run spatial/geometry3d/demo_raylib`
    - ✅ [Quadtree][quadtree] `odin run spatial/quadtree/demo_raylib`
    - ✅ [Octree][octree] `odin run spatial/octree/demo_raylib`
    - ✅ [Grid collision 2D][grid_collision2d] `odin run spatial/grid_collision2d/demo_raylib`
    - ✅ [Grid collision 3D][grid_collision3d] `odin run spatial/grid_collision3d/demo_raylib`
    - ✅ [Grid pathfinding][grid_pathfinding] (A*) `odin run spatial/grid_pathfinding/demo_raylib`
    - ✅ Marching squares (outline and fill of a scalar field) `odin run spatial/marching_squares/demo_raylib`
    - ✅ Isosurface 3D (editable 3D terrain) `odin run spatial/isosurface3d/demo_raylib`
    - ✅ [BSP 2D][bsp2d] `odin run spatial/bsp2d/demo_raylib`
    - ✅ [BSP 3D][bsp3d] `odin run spatial/bsp3d/demo_raylib`
    - ✅ [CSG 3D][csg3d] `odin run spatial/csg3d/demo_raylib`
    - ✅ Heightmap (biomes from noise) `odin run spatial/heightmap/demo_raylib`
    - ✅ Terrain level of detail (merged chunks, stitched edges) `odin run spatial/terrain_lod/demo_raylib`
    - ✅ Foliage (plants from a hash per cell, levels, brush, budgeted culling) `odin run spatial/foliage/demo_raylib`
    - ✅ Impostor (far plants as baked octahedral cards, blend of three views) `odin run spatial/impostor/demo_raylib`
    - ✅ Navmesh (bake a heightmap, path between clicks) `odin run spatial/navmesh/demo_raylib`
    - ❎ [Geometry2D][geometry2d] `odin run spatial/geometry2d/demo_raylib`
        - ✅ shapes [point, line, circle, rectangle, triangle, ray]
        - ✅ overlap
        - ✅ contains
        - ✅ intersect
        - ❎ closest
        - ❎ project
        - ❎ envelope

### Without a window (tested with `odin test <lib>`)
- ✅ [ai_messaging][ai_messaging]
- ✅ [binary_serialization][binary_serialization]
- ✅ [browser_automation][browser_automation]
- ✅ [browser_extension][browser_extension]
- ✅ [cross_platform_development][cross_platform_development]
- ✅ [demo_kit][demo_kit]
- ✅ [freenet][freenet]
- ✅ [openid_connect][openid_connect] (and its `blake3_hash`)
- ✅ [peer_to_peer][peer_to_peer]
- ✅ [scratch_memory][scratch_memory]
- ✅ [simd_dispatch][simd_dispatch]
- ✅ [spacetimedb][spacetimedb]
- ✅ [terminal_multiplexer][terminal_multiplexer]
- ✅ [terminal_ui][terminal_ui] (cmd, PowerShell and POSIX terminals)
- ✅ [thread_lanes][thread_lanes]
- ✅ [timed_wait][timed_wait]
- ✅ [unicode_data][unicode_data]
- ✅ [virtual_terminal][virtual_terminal]
- ✅ [web_file_server][web_file_server]
- ✅ [godot_extension][godot_extension] builds with `odin check godot_extension -no-entry-point`
