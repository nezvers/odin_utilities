# meshoptimizer: to do

- (medium) Finish the Box3D Issues "Ghost Collisions" sample: it welds vertices exactly where the C++ calls `meshopt_remesh`; `meshopt.Remesh` is bound, so port it (`box3d_physics/samples/issues`).
- (medium) Show the base color texture in the preview (decode PNG/JPEG with the uvs; the textures are carried through to the saved .glb as bytes, but the viewer paints the color factor only).
- (low) The other material fields (metallic, roughness, emissive, alpha mode) are not kept.
- (low) `.gltf` with external buffers: read them from the folder of the file.
- (low) The web build of the viewer: needs a glTF reader that builds for `js_wasm32` (`gltf_models` imports `core:testing`) and a drop on the page.
- (later) Karl2D drop events on Linux (X11 and Wayland) in the fork.
