# noise

## Build and run

Run from the folder of the library (`cd noise`).

```sh
odin test . -strict-style -vet               # the library tests
odin test demo_common -strict-style -vet     # the scripts of the demos, headless
odin run demo_raylib                         # the demos: texture, node chain, node graph, terrain, gpu
odin run demo_karl2d                         # the same, the GPU side drawn by the shader
odin run tool/gpu_check                      # CPU against GPU on every preset (hidden window)
```

<img src="demo_common/captures/karl2d/terrain.png" alt="Noise demo: terrain built from a 3D noise grid (Karl2D)." width="480">

<img src="demo_common/captures/karl2d/graph.png" alt="Noise graph editor: nodes with a live preview of the output (Karl2D)." width="480">

Node based noise: a port of [FastNoise2](https://github.com/Auburn/FastNoise2) (Jordan Peck, MIT licence) to Odin. A tree of nodes (Perlin, Simplex, Cellular, fractals, blends, domain warps, ...)
is evaluated over many positions at once, the values staying in SIMD registers (`#simd[4]f32`, or 8 lanes with `-define:NOISE_LANES=8`). Results are the reference's to within float rounding.
It is a library of its own, not part of `game_math`: it is a tree evaluator with a table of its kinds, not a set of formulas.

```odin
nodes: [8]noise.Node
tree: noise.Noise
noise.NoiseInit(&tree, nodes[:])
perlin: i32 = noise.NoiseNew(&tree, .Perlin)
noise.NoiseSetFloat(&tree, perlin, noise.NoiseVariableIndex(.Perlin, "Feature Scale"), 50)
fbm: i32 = noise.NoiseNew(&tree, .FractalFBm)
noise.NoiseSetLookup(&tree, fbm, 0, perlin)
image: [256 * 256]f32
range := noise.NoiseGrid2D(&tree, fbm, image[:], 0, 0, 256, 256, 1, 1, seed = 1337)
```

- Memory: the nodes live in a buffer the caller gives; a full buffer makes `NoiseNew` return `NONE`. Generation writes into the caller's slices.
- Kinds, variables, lookups (sources that must be a node), hybrids (a node or a constant) with defaults and ranges: `NODE_INFO` in `noise_metadata.odin`, generated from the reference, so a tool builds its controls from it.
- Generation: `NoiseGrid2D/3D/4D` (uniform grids), `NoisePositions2D/3D/4D` (position arrays), `NoiseSingle2D/3D/4D`, `NoiseTileable2D`; each returns the smallest and largest value.
- Strings of the FastNoise2 Node Editor: `NoiseFromEncoded` builds the tree of an encoded string (a node used twice is one node), `NoiseToEncoded` writes one (the editor's own strings come back identical).
- Editing: `NoiseConnectLookup/Hybrid` refuse a connection that would make a loop (`NoiseDepends`), `NoiseRemove` takes a node out and renumbers the sources.
- GPU: `NoiseGlsl` writes a GLSL fragment shader of a tree (one function per node); `glue_raylib` runs it and reads the values back (`GlslFlavor.FLOAT_TARGET`: a 32 bit float target, exact; `FLOAT_TARGET_ES`: the same in GLSL ES 3.00 for WebGL 2 (`odin run tool/webgl_check` compiles every preset in a headless browser and compares it with the CPU; `tool/gpu_check -- --es` checks every kind on the desktop driver); `PACKED`: 24 bits in an 8 bit target, limited to -8 .. 8). Demo `gpu` and `tool/gpu_check` compare it with the CPU.

## The reference tool (local, optional)

`tool/reference` talks to a local build of FastNoise2 (the library reads nothing from it): `odin run tool/reference -- metadata` writes `noise_metadata.odin`, `-- compare [kind]` compares every kind with
the reference on grids with defaults, changed values, hybrid nodes and every enum value, `-- encoded` compares decoded strings. Clone FastNoise2 into `references/FastNoise2` (git ignored) and build it with cmake
as a shared library into `references/FastNoise2/build_ref` (`STRICT_FP=ON`, no tools, no tests, Release); the DLL's folder has to be on `PATH` to run the tool. The committed tests do not need it.

## Known limits
- GLSL covers every kind (`odin run tool/gpu_check -- <Kind>` checks one against the CPU for 2, 3 and 4 axes). The packed output (`--packed` of the check, for targets that are not float) saturates outside -8 .. 8; `White` and `ConvertRGBA8` (their value is made of bits) are not compared. The shader has no fused multiply add, so values differ from the CPU by about 1e-6, and a sharp noise can differ by a few thousandths on a sample whose position is one ulp apart.
- The `node graph` demo is the editor view (boxes, wires, previews, copy and paste of the editor's strings); its view moves by dragging the empty canvas or in the minimap; Undo/Redo (buttons, Ctrl+Z, Ctrl+Y) step through edits (a drag or a slider is one step, 32 deep); Shift + drag on the empty canvas (or Shift + click) picks a group of boxes: they move, delete and Duplicate together (the wires inside the group are copied with it); a wire can start from an input port too.
- Karl2D can not read a picture back: its adapter (`glue_karl2d`, `GlslFlavor.IMAGE_KARL2D`) draws the shader on the screen, with no comparison against the CPU. Its shader language has no float bit casts, so `White` and `ConvertRGBA8` have no Karl2D shader (`ok == false`).
- `GeneratorCache` does not remember anything (the source is evaluated again where the reference reuses its last answer); `Gen` of a node used by two parents is evaluated twice.
- `DomainWarpFractalProgressive` and `Independent` agree with the reference to 3e-2, not 2e-4: they warp positions that were warped before, so the rounding difference of the reference's fused multiply adds grows with the octaves.
