# meshoptimizer: to do

- (medium) Finish the Box3D Issues "Ghost Collisions" sample: it welds vertices exactly where the C++ calls `meshopt_remesh`; `meshopt.Remesh` is bound, so port it (`box3d_physics/samples/issues`).
- (medium) Run the build and the tests on ARM64 (QEMU): the library, the viewer headless (Linux x86_64 passed).
- (medium) Viewer: a second window layout (one big view with a toggle between original and optimized) and a slider that blends between them.
- (medium) A helper for meshlets and for the compression round trip (encode, size before and after) in `pipeline.odin`, shown in the viewer as numbers and as meshlet colors.
- (medium) Several meshes and materials: keep the primitives apart in `mesh_io` and run the chain per mesh, so a textured model keeps its materials when saved.
- (low) `.gltf` with external buffers: read them from the folder of the file.
- (low) The web build of the viewer: needs a glTF reader that builds for `js_wasm32` (`gltf_models` imports `core:testing`) and a drop on the page.
- (later) Karl2D drop events on Linux (X11 and Wayland) in the fork.
