# box3d_physics TODO

- (low) `SetGroundShape`: the C++ draws the ground with a procedural grid material; the ground here is a plain shaded box.
- (medium) Window captures: `box3d_physics_ragdoll_box`, `box3d_physics_robustness_highmassratio1` and `box3d_physics_vehicle_wagon` differ from the stored pictures on raylib and Karl2D alike (2 437 to 9 593 pixels, the same count on both, so the simulation moved, not the drawing; found 2026-12-25): find the change, then fix it or `--update` with a look at the pictures.
