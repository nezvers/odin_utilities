# noise TODO

- (low) Node graph: copy of a group of boxes (box selection).
- (later) A compute shader path (GLSL 430) that fills a buffer: the vendored raylib is built without compute shaders (`rlLoadComputeShaderProgram` is not in it) and Karl2D has none; the float render target already gives exact values.
- (medium) Run the ES shader in a real WebGL 2 page (raylib web build with a float render target); desktop checks pass, a browser run is not done.
