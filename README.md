# odin_utilities
 Collection of Odin utility libraries for game and app development.    
 Libraries are bite sized and data only and avoiding allocations if possible.    
 Each one comes with demo example and if needed glue code at least for Raylib.    

## Run a library demo
Every library with a window has two thin demo programs that share one set of demos: `demo_raylib/` (raylib, comes with Odin's `vendor:raylib`) and `demo_karl2d/` (Karl2D).

**Setup, once on a fresh clone.** The Karl2D demos and the `glue_karl2d` packages import a `karl2d/` folder next to the libraries: a git submodule, [nezvers/karl2d_fork](https://github.com/nezvers/karl2d_fork) (branch `render3d`: Karl2D plus the 3D layer these libraries use), not the upstream Karl2D, pinned to the commit these libraries were tested with. Clone with the submodule, or fetch it afterwards:

```sh
git clone --recurse-submodules <repository url>
git submodule update --init --depth 1 karl2d       # in a clone made without --recurse-submodules
git submodule update --init karl2d                  # after a pull that moved the pinned commit
```

A plain `git clone` leaves `karl2d/` empty: the Karl2D demos and `glue_karl2d` packages then fail with "Path does not exist", every other library works. `git status` does not report the submodule as modified when it stands on another commit (`ignore = all`), so after a `git pull` run the last command above. One command gets it when it is missing and, on Linux, also gets the system libraries and compilers a window program needs; running it again changes nothing that is already there:

```sh
odin run tool/setup                                  # the Karl2D fork and what a window program needs
odin run tool/setup -- --check                       # changes nothing, says what is missing
odin run tool/setup -- tilemap/demo_karl2d           # the same, then runs that demo
```

**Run a demo** from this folder. `-out:` puts the executable in the library's own folder, beside its assets, so no demo overwrites another (the executables are git ignored):

```sh
odin run tilemap/demo_raylib -out:tilemap/demo.exe     # raylib, writes tilemap/demo.exe
odin run tilemap/demo_karl2d -out:tilemap/demo.exe     # the same demos on Karl2D
```

Libraries without a window (`binary_serialization`, `peer_to_peer`, ...) have no demo; run their tests with `odin test <library> -strict-style -vet`. A library's own `README.md` starts with its exact commands (`## Build and run`).

## Overview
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
    NET["<b>Online</b>"] --> NETL["peer_to_peer · virtual_lan · freenet<br/>spacetimedb · openid_connect"]
    WEB["<b>Web</b>"] --> WEBL["web_build · web_file_server<br/>browser_extension · browser_automation"]
    TERM["<b>Terminal</b>"] --> TERML["terminal_ui · virtual_terminal<br/>terminal_multiplexer"]
    PLUG["<b>Plug-ins</b>"] --> PLUGL["godot_extension · openfx"]
    DEV["<b>Dev tools</b>"] --> DEVL["hot_reload · project_automation · demo_kit<br/>reports · cross_platform_development<br/>device_monitoring"]
    LOW["<b>Low level</b>"] --> LOWL["scratch_memory · thread_lanes · simd_dispatch<br/>timed_wait · binary_serialization · make_directories<br/>compute_shaders"]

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

## Coding agents
`AGENTS.md` has the layout and style rules; `.claude/skills/` has the memory management strategy these libraries follow. Claude Code picks both up from a clone with nothing to install.

## Build and check (run in this folder, for a quick check of the whole repository)

Every command below runs from `odin_utilities`. To work on one library `cd` into its folder instead: its README starts with the build commands for that folder.

```sh
odin run tool/setup                      # once on a fresh clone: the Karl2D submodule, on Linux also the libraries and tools the demos need (install clang first: Odin links with it)
odin run tool/steam                      # Steam Deck: builds the demos and adds them to Steam as non-Steam games (`-- --start <library>` starts one)
odin run tool/test                       # tests of the packages with uncommitted changes and of what imports them
odin run tool/test -- --all              # every package (ends with "all N packages passed")
odin run tool/test -- <lib> <lib>/demo_common   # chosen packages
odin run tool/test -- --cross --all      # compile check for linux_amd64 and darwin_arm64
odin run tool/test -- --browser          # also the checks that need a browser
odin run tool/test -- --check-goldens    # stored pictures against the current look
odin check <lib>/demo_raylib -strict-style -vet     # one demo on raylib
odin check <lib>/demo_karl2d -strict-style -vet     # the same on Karl2D
odin run <lib>/demo_raylib               # run a demo
odin run tool/todo                       # what is left to do
odin run tool/ci                         # the newest GitHub workflow runs
odin run tool/worktree -- new <name>     # a working copy of your own on a branch agent/<name> (beside the checkout), for a pull request
odin run tool/worktree -- list           # the worktrees, ahead/behind origin/main, uncommitted changes (also: sync, remove <name>, prune: deletes merged agent/ branches on origin)
odin run tool/hooks -- install           # the pre-push hook (shared by every worktree)
```
