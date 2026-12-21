# box3d_physics TODO

- (medium) A dropdown and a plot widget in `ui.odin` (Combo cycles now; the velocity and load history plots are missing).
- (medium) Selection highlight and `SetGroundShape` equivalent for the samples that mark a ground shape.
- (medium) Profile and solver panels (`HasSolverControls`, `HasProfile` of the C++ samples).
- (low) Release event for sliders (`IsItemDeactivatedAfterEdit`): samples that rebuild on release rebuild on every change or on mouse release.
- (later) Web build: needs Box3D compiled for `js_wasm32`.
- (later) Port meshoptimizer's simplify for the Issues Ghost Collisions sample.
- (medium) Try the web build with the wasm object of vendor:box3d (`js_wasm32`).
- (medium) Report the `LocalManifold.points`, `InvMulQuat` and `#by_ptr` binding bugs to Odin.
