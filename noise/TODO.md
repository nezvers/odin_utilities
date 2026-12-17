# noise TODO

- (low) Node graph: copy of a group of boxes (box selection).
- (later) A compute shader path (GLSL 430) that fills a buffer: the vendored raylib is built without compute shaders (`rlLoadComputeShaderProgram` is not in it) and Karl2D has none; the float render target already gives exact values.
- (medium) Run the ES shader (`FLOAT_TARGET_ES`) in a real WebGL 2 page; the Karl2D page runs and its shader compiles in Chrome (a check of the gpu demo, `demo_kit/tool/web -- noise --scripts`), but through Karl2D, not the ES text.
