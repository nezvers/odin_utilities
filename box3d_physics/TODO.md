# box3d_physics TODO

- (low) `SetGroundShape`: the C++ draws the ground with a procedural grid material; the ground here is a plain shaded box.
- (low) Release event for sliders (`IsItemDeactivatedAfterEdit`): samples that rebuild on release rebuild on every change or on mouse release.
- (low) Workers slider and SSE2 fallback of the Solver section (no task system in the samples).
- (later) Web build: needs Box3D compiled for `js_wasm32`.
- (later) Port meshoptimizer's simplify for the Issues Ghost Collisions sample.
