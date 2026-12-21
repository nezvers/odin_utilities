# meshoptimizer: to do

- (medium) Finish the Box3D Issues "Ghost Collisions" sample: it welds vertices exactly where the C++ calls `meshopt_remesh`; `meshopt.Remesh` is bound, so port it (`box3d_physics/samples/issues`).
- (low) Textures: the parts keep the base color factor only, not the base color image or other material fields (metallic, roughness, emissive, alpha).
- (low) `.gltf` with external buffers: read them from the folder of the file.
- (low) The web build of the viewer: needs a glTF reader that builds for `js_wasm32` (`gltf_models` imports `core:testing`) and a drop on the page.
- (later) Karl2D drop events on Linux (X11 and Wayland) in the fork.
