# meshoptimizer

## Build and run

Run from this folder (`cd meshoptimizer`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin run tool/build_lib                              # once: clones the meshoptimizer sources into source/ (git needed) and builds the static library into lib/ (clang++ and llvm-ar on Windows, c++ and ar elsewhere)
odin test . -strict-style -vet                       # bindings: struct layout, remap, simplify, codecs, meshlets, the optimization chain
odin test mesh_io -strict-style -vet                 # OBJ and glTF reading, OBJ and GLB writing
odin test ../rendering/software -strict-style -vet      # the software renderer of the viewer (see ../rendering)
odin run tool/meshoptimizer_cli -- model.glb -o small.glb --ratio 0.25      # the command line tool, `--help` lists the options
odin run demo_raylib                                 # the viewer on raylib
odin run demo_karl2d                                 # the same on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet             # demo script, headless
```

Odin bindings for [meshoptimizer](https://github.com/zeux/meshoptimizer) (Arseny Kapoulkine, MIT) 1.3, a library to make triangle meshes faster to render and smaller to store: vertex remap and welding, vertex cache, overdraw and vertex fetch ordering, simplification (with attributes, sloppy, pruning, points), index, vertex and meshlet compression, meshlets and cluster bounds, tangent and normal generation, spatial sort. Plus what makes it usable in a program: one call that runs the usual chain, readers and writers for OBJ and glTF, a software renderer, a command line tool and a viewer.

The library is not in the repository: until `tool/build_lib` has run, compiling stops with the exact command (like Odin's vendor packages). The tool fetches the sources itself and builds a native library and, when `wasm-ld` and Odin's `vendor/libc-shim` are there, an object for the web (`js_wasm32`); `MESHOPTIMIZER_SOURCE=<checkout>` uses sources you already have.

## Library
- Package `meshopt` (this folder): `meshoptimizer.odin` has the bindings of `src/meshoptimizer.h` (the C interface: `meshopt_simplifyWithAttributes` is `meshopt.SimplifyWithAttributes`, `meshopt_Meshlet` is `meshopt.Meshlet`, option masks are `bit_set`s: `{.LockBorder, .Prune}`). The C++ templates are not bound; indices are `u32`. `pipeline.odin` is the embeddable part (`MeshOptimize`, `MeshAnalyze`, `MeshCompress`: encode, decode and compare, `MeshMeshlets`):

```odin
settings: meshopt.Settings = meshopt.SETTINGS_DEFAULT      // weld, simplify to half, vertex cache, overdraw, vertex fetch
settings.simplify_ratio = 0.25
out_vertices := make([]meshopt.Vertex, len(vertices))      // the caller owns the output, as big as the input
out_indices := make([]u32, len(indices))
result: meshopt.Result
if meshopt.MeshOptimize(vertices, indices, settings, out_vertices, out_indices, &result) {
    use(out_vertices[:result.vertex_count], out_indices[:result.index_count])    // result.before and result.after: ACMR, ATVR, overfetch, overdraw
}
```
- `mesh_io/` (package `meshopt_io`): `MeshLoad(bytes, format)` for `.obj`, `.gltf` (with `directory` set, its `.bin` and image files are read from there), `.glb`; `MeshSaveObj`, `MeshSaveGlb`; `MeshLoadFile` and `MeshSaveFile` for the files of the operating system.
- The viewer draws with the software renderer of [rendering](../rendering/README.md) (`rendering/software`, with `texture`, `camera` and `mesh`): an RGBA buffer the caller owns, orbit camera, shaded, per triangle colors and normal colors, edges, textures with mipmaps and normal maps. Where the framework has a GPU renderer (`rendering/glue_raylib`, `rendering/glue_karl2d`, set in `demo_raylib/gpu.odin` and `demo_karl2d/gpu.odin`) a switch "GPU renderer" shows the two views from the GPU instead: lit surfaces with colors, textures and normal maps; the script checks that the GPU picture matches the software one.
- `tool/build_lib`: fetches and builds the library. `tool/meshoptimizer_cli`: reads a mesh, runs the chain, writes `.obj` or `.glb`, prints the numbers before and after.
- `demo_common/` (+ thin `demo_raylib`, `demo_karl2d`): the viewer.

## The viewer
Open a model with the file browser or drop a `.obj`, `.gltf` or `.glb` on the window (raylib everywhere, Karl2D on Windows). The panel runs the chain on every change and shows the original and the optimized mesh side by side with one orbit camera: left button turns, right or middle button moves, wheel zooms, F frames the model, and the layout switch shows one view at the width of both. Save writes the optimized mesh as `.glb` or `.obj`. Colors by triangle make the work of the simplifier visible, edges show the triangles.

## Known limits
- Not bound: the C++ index templates, `meshopt_generateVertexRemapCustom` callbacks work but have no helper, the opacity micromap and remesh procedures are bound without a helper.
- The chain handles one mesh with positions, normals and one uv set; a glTF is merged into one mesh (node transforms applied, skins and animation ignored). Every glTF primitive stays a part with the base color factor of its material (`mo.Part`): the chain optimizes each part on its own (`MeshOptimizeParts`, a vertex that two parts share is written for each), the viewer paints the parts with their colors and `.glb` saves write them as materials. The base color image of a material is carried as bytes (`MeshLoadModel`, `MeshSaveGlbModel`, never decoded) so a saved `.glb` keeps its texture; the viewer decodes PNG and JPEG (8 bit) and paints them with the uvs (trilinear over mipmaps, per pixel level of detail, repeating, texture times the color factor), and the metallic, roughness, emissive, alpha mode and double sided fields of a material are kept in the part and written again and so are the normal, metallic roughness, emissive and occlusion textures (carried as bytes like the base color image, the software renderer draws the normal map, with a switch in the panel, and the emissive color and the occlusion map (raylib's GPU renderer too), not the metallic roughness map; smooth lighting needs the `tangents` buffer of `RenderParts`, as the viewer gives it). A `.gltf` with its `.bin` and image files next to it opens from the file browser or a drop (the viewer reads them from the folder of the file; a missing image only costs the texture, a missing buffer fails the load); data URIs work everywhere.
- The library is built without the allocator cache (`MESHOPTIMIZER_ALLOC_NOCACHE`) and with `operator new` mapped to `malloc`, so no C++ runtime is linked. Tested on Windows x64 (library, viewer on raylib and Karl2D), Linux x86_64 (library and tests, `c++` and `ar`), Linux ARM64 (library and tests under QEMU) and compiled for the web; macOS is built by the same tool but was not run.
- The viewer renders on the CPU and opens meshes up to 400 thousand vertices and 500 thousand triangles. The viewer is also a web page (`odin run demo_kit/tool/web -- meshoptimizer`): files open through the chooser of the browser and saves are downloads; a `.gltf` that points to files next to it cannot be read there (data URIs and `.glb` work), and there is no drop and no GPU switch.
