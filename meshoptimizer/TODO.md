# meshoptimizer: to do

- (medium) Finish the Box3D Issues "Ghost Collisions" sample: it welds vertices exactly where the C++ calls `meshopt_remesh`; `meshopt.Remesh` is bound, so port it (`box3d_physics/samples/issues`).
- (low) The web build of the viewer: needs a glTF reader that builds for `js_wasm32` (`gltf_models` imports `core:testing`) and a drop on the page.
- (later) Karl2D drop events on Linux (X11 and Wayland) in the fork.
- (medium) The software renderer in preview/ has grown past a mesh preview (orbit camera, depth buffer, textures with mipmaps, normal maps, parts): move it to a library of its own that others can use (ox3d_physics has a draw list of its own, spatial demos draw 3D meshes by hand), keep only the viewer here.
