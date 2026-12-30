# Gaussian splats

## Build and run

Run from this folder (`cd gaussian_splats`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin run tool/fetch                                                  # download every capture the demos, tests and tools use into ../assets/gaussian_splats (size and SHA-256 checked, what is there is kept) and make the chunked files the demo streams from them (bonsai, garden, lego; `-- --no-chunk` skips that); `-- --list` shows size, source and licence, `-- --check` only compares, `-- plush garden` picks some
odin run demo_raylib                                                 # demo: the dcsplat splat garden made in code, drawn by the CPU reference (L loads the plush capture when it is there)
odin run demo_karl2d                                                 # the same demo on Karl2D
odin run demo_karl2d -o:speed -define:SPLATS_MEASURE=true -define:DEMO_TEST=true -define:DEMO_VSYNC=false   # times the draw on the graphics card at the whole garden, with its difference from the CPU reference (also demo_raylib)
odin test . -strict-style -vet                                       # tests
odin test demo_common -strict-style -vet                             # demo script, headless
odin test glue_gltf -strict-style -vet                               # the glTF KHR_gaussian_splatting reader
odin run tool/chunkfile -- ../assets/gaussian_splats/bicycle-7k-mini.splat ../assets/gaussian_splats/bicycle-7k-mini.splatc --flip-y [--packed]   # a chunked file for streaming, harmonics of a .ply included (demo key U reads bonsai-7k.splatc or garden-7k.splatc)
odin run tool/web_stream -- --measure assets/gaussian_splats/bonsai-7k.splatc 150 3   # (a path from odin_utilities; when the page streams a real file: how fast its pages arrive with every fetch delayed 150 ms and 3 pages read ahead; it also prints when the first picture was drawn and when the view was complete)
odin run tool/web_stream   # the page of the demo, in a headless browser, streams a small chunk file made on the spot (Chrome, Edge or Firefox)
odin run tool/spzconvert -- in.spz|in.ply out.spz [--fast|--best] [--stored] [--sh-bits 5 4] [--fractional N]   # an SPZ file (version 1 to 4) as version 4 with the library's own zstd encoder (the sample: 18.1 MB gzip file to 18.9 MB, 19.4 MB with --fast)
odin run tool/inspect -- ../assets/gaussian_splats/plush.splat       # import a capture and print what is left (add a number for the budget, --flip-y)
```

<img src="demo_common/captures/karl2d/splats_end.png" alt="Gaussian splats demo: the splat garden drawn from a camera (Karl2D)." width="480">

<img src="demo_common/captures/karl2d/splats_objects.png" alt="Gaussian splats demo: splats blended with solid objects in the scene (Karl2D)." width="480">

Gaussian splats on the CPU: reading the `.splat` stream (32 bytes a splat) and getting a capture ready to draw. No engine, no allocation: you give every buffer. Imports `core` only.

```odin
import splats "gaussian_splats"

all := make([]splats.Splat, splats.SplatCount(bytes))
scratch := make([]f32, len(all))
splats.SplatDecode(bytes, all)
kept := splats.SplatsImport(all, scratch)       // drop faint, giant and far splats, fit the scene to a size
splats.SplatsOrder(all[:kept])                  // most important first: a prefix is the cheapest level of detail
splats.SplatsFlipY(all[:kept])                  // most captures are y down
rotation, found := splats.SplatsLevel(all[:kept], sample, distances, 7)
if found { splats.SplatsRotate(all[:kept], rotation) }
```

`SplatsProject` turns splats into screen ellipses for a `View` (`ViewMake(eye, target, up, width, height, fov)`): centre, depth, two half axes, covariance, colour. `ProjectedAlpha` is the Gaussian falloff at a pixel. `SplatsDraw(projected, order, pixels, width, height)` blends them over an RGBA8 buffer (the reference picture a GPU draw must match). `Budget` (`BudgetMake`, `BudgetUpdate(&b, measured_ms)`) sizes the prefix of the importance order from the last frame time: a damped proportional controller (square root of target / measured, at most +25 percent or -50 percent a frame, a 4 percent dead band, limits `minimum` and `maximum`). `ChunksBuild(splats, chunks)` cuts a big cloud into chunks by a grid in space (in place, each chunk most important first) and `ChunksSelect(chunks, view, budget, candidates, out)` picks a prefix of every visible chunk for a view, nearest densest, within a budget; draw each pick with `SplatsProject(splats[chunk.start:][:pick.count], view, out, chunk.start, pick.grow)`. `SplatsSort(projected, order, keys, &counts)` gives the back to front order (counting sort on 1/z, 4 096 buckets, caller storage; exact within one bucket).

A `Splat` is 64 bytes: position, colour and opacity, the covariance as a factor (`Sigma = M * Mt`, `axes[j]` is column j of M) and a lighting normal (the shortest axis scaled by how flat the splat is). The design comes from the analysis of a Dreamcast splat renderer: `rendering/docs/SPLATS_DCSPLAT.md`.

### In rendering's scene

[rendering](../rendering/README.md)'s scene drawers (`SceneDraw` of its glues) draw lit, shadowed and tone mapped shapes and models into a multisampled float target, and call a hook of yours in it. Draw the splats there, in the `.TRANSPARENT` stage, with a `View` of the scene's camera at the target's size, and `HookSceneOf` makes the glue fade them against the drawer's own linear depth (no second draw of the scene; the splats are not depth tested, so at softness 0 the fade is the cut at the shapes) and decode their colours to linear light, tone mapped once with everything else:

```odin
// raylib; Karl2D the same with the Karl2D glue and rk (the hook runs inside the drawer's scene)
view := splats.ViewMake(eye, target, up, width, height, fov_degrees, near)    // the scene's camera
hook :: proc(data: rawptr, hook_view: rr.SceneHookView) {
    if hook_view.stage != .TRANSPARENT { return }
    sr.DrawerDraw(&drawer, all, projected, order, view, scratch[:], nil, 0.3, sr.HookSceneOf(hook_view))
}
rr.SceneDraw(&scene_drawer, {scene = &scene, frame = frame, sky = &sky, hook = {draw = hook, depth = true}}, width, height, background)
```

The second demo, **scene**, does that with the garden among a crate, a ball inside the knot, a wall and a ball in the grass: **P** leaves the splats out, **S** switches the soft fade, **LEFT** / **RIGHT** turn the camera.

<img src="demo_common/captures/karl2d/splats_scene.png" alt="the splat garden drawn through the scene drawer's hook among lit and shadowed shapes (Karl2D)" width="480">

Known limits:
- The `.splat` stream and the trainer `.ply` (`PlyDecode`: binary little endian, band 0 colour) are read (tested on a real 1.16 million splat file when it is in `assets/gaussian_splats`); the SPZ format of Niantic (versions 1 to 3, `SpzDecode` / `SpzDecodeSh` take the bytes after gunzip, z is mirrored with `SplatsFlipZ`; version 4 (zstd frames) goes through `SpzV4PlainSize` / `SpzV4Unpack`, which fill the plain layout of version 3 (a zstd decoder of its own, `zstd.odin`: no dictionaries, extension frames skipped, the frame's content size and xxHash64 checksum are checked); `SpzV4Write` writes a cloud back as a version 4 file (`SpzV4WriteSizes` for the buffers, `SplatsFromTrainerFrame` for a cloud from a trainer `.ply`, `sh1_bits` and `sh_rest_bits` to keep fewer bits of the harmonics as Niantic does, `dc` (`PlyDecodeDc`) for colours beyond 0 to 1; with a `ZstdEncoder` the frames are compressed (`zstd_encode.odin`, `zstd_sequences.odin`: Huffman coded literals and a hash chain match finder with repeat offsets and per block FSE tables; `ZstdEncoder.fast` for a twice as fast, 3 percent bigger result, `ZstdEncoder.best` an optimal parse, 3.5 times slower and 4 percent smaller, matches reach back 256 KiB: the 786 000 splat sample goes from 51 MB to 19 MB in 3.7 s, libzstd level 19 gets about 17 MB), without one they are stored); tested on a real 786 000 splat sample when it is in `assets/gaussian_splats`) is read too; glTF with `KHR_gaussian_splatting` (ellipse kernel) is read by the sub package `glue_gltf` (`GltfSplatsCount`, `GltfSplatsShDegree`, `GltfSplatsDecode` on a parsed `gltf2.Data`, node transforms applied, `GltfSplatsRotation` for the harmonics frame, z mirrored by the caller; `tool/inspect` and `tool/chunkfile` take `.gltf` and `.glb`; tested on files built in memory and on a real 242 000 splat file; demo key J shows it).
- Colour is the band 0 colour; spherical harmonics (bands 1 to 3, from a `.ply`) are evaluated on the CPU by `ShShade` (`sh.odin`, 15 half floats per channel in file order outside `Splat`, `Splat.id` points into them); the GPU draws shade themselves when `DrawerSetSh` gave them the coefficients as a texture and `DrawerDraw` an `ShView`, otherwise they take the colour `ShShade` wrote into `Projected`.
- Demo (scene list, entry "Bicycle, in chunks") draws a big capture through the chunk path on the GPU (needs `assets/gaussian_splats/bicycle-7k-mini.splat`, not in the repository: `odin run tool/fetch`).
- Chunks: at most 4 096 (16 cells an axis), the whole cloud in memory unless it is streamed from a chunked file (`StreamFetch`: a pool of blocks, prefixes read within a byte budget, one synchronous reader; `StreamPrefetch` reads the coarsest prefix of chunks just outside the view into free blocks), `grow` is the measured coverage after `ChunksCoverage` (one time, about 5 s for 4 million splats), else an area estimate.
- The only draw is the CPU reference (`SplatsDraw`: plain, no tiles, about 50 ms for 9 000 splats at 480 x 270); the GPU draws are `glue_raylib` and `glue_karl2d` (`DrawerDraw`: one instanced quad draw, the vertex shader repeats `SplatProject`, the fragment shader the falloff; the CPU sorts back to front). Measured against the CPU reference in the demo (key G, then C): mean difference 0.06 of 255 on raylib, 0.23 on Karl2D (D3D11).
- Opaque objects: `SplatsDraw(..., scene)` and the GPU draws (`DrawerSetScene`, `softness` of `DrawerDraw`) take a `SceneDepth` (depth along the view of the opaque scene) and fade a splat where it meets it (`SceneFade`: smoothstep over `softness`). The splat's depth range (`Projected.depth_extent`, half its thickness along the view) is taken into account: it fades from the near face of the chord of its ellipsoid along the pixel (the depth given the pixel: its middle follows `depth_slope`, its half length is `depth_extent` times sqrt(1 - r2)) over that chord plus the softness, so a splat that crosses an object is cut by the part in front, per pixel; the demo's objects (`ObjectsRender`: spheres and a floor, or a mesh drawn by `rendering/software`, whose depth buffer is in the same convention) are the example. Checked on raylib, Karl2D D3D11 and WebGL against the CPU reference (under 1 of 255 on the desktop ones).
- `SplatsLevel` finds a floor that holds at least 1 percent of the sample; a scene with a thin floor and a tall subject can fall under it (the identity rotation and `found = false` are returned).
- The sample captures (`assets/gaussian_splats`) are git ignored and third party, mostly non commercial: `odin run tool/fetch` downloads all of them (see "Captures and licences" below).

## Captures and licences
The code of this library is under the repository's licence. The captures are **not** part of it and are not committed: `odin run tool/fetch` downloads them into `assets/gaussian_splats` (git ignored), every file by a fixed URL, checked against its listed size and SHA-256, so a fresh clone gets the same bytes and a changed upstream file is refused instead of used. `odin run tool/fetch -- --list` prints this table with what is there; `-- --check` exits 1 when a file is missing or differs.

| Files | From | Terms |
|---|---|---|
| `plush.splat`, `nike.splat` | [cakewalk/splat-data](https://huggingface.co/cakewalk/splat-data) | no licence stated; the sneaker capture shows a brand logo |
| `bonsai-7k-mini.splat`, `bicycle-7k-mini.splat`, `kitchen-7k.splat`, `garden-7k.splat`, `room-7k.splat`, `playroom-7k.splat`, `bonsai-7k.ply` | [dylanebert/3dgs](https://huggingface.co/datasets/dylanebert/3dgs) | no licence stated; trained from the Mip-NeRF 360 (bonsai, bicycle, kitchen, garden, room) and Deep Blending (playroom) research datasets with the original 3D Gaussian Splatting trainer, which is licensed for non-commercial use |
| `hornedlizard.spz` | [nianticlabs/spz](https://github.com/nianticlabs/spz) `samples/` | the repository is MIT (Niantic Labs) |
| `khr_lego/lego.gltf`, `khr_lego/lego.bin` | [McNopper/OpenGL](https://github.com/McNopper/OpenGL) `Binaries/` | the repository is MIT (Norbert Nopper); the scene looks like the NeRF synthetic "lego" (a Blender model, CC BY 3.0 there): keep the credit when it is shown |

Treat the splat captures as research use only: check each source's terms before distributing anything built from them (a video, a build with the files inside, a web page that serves them). Files made from them (`.splatc`, made by `tool/fetch` itself with `tool/chunkfile`, `.spz` version 4 by `tool/spzconvert`) carry the same terms. The original 3D Gaussian Splatting work is Kerbl et al., *3D Gaussian Splatting for Real-Time Radiance Field Rendering* (SIGGRAPH 2023); the `.splat` format is from [antimatter15/splat](https://github.com/antimatter15/splat).
