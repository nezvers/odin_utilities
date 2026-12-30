package render_karl2d

// The shape shaders of rendering/scene for the layer's custom shaders (GLSL for GL and WebGL 2, HLSL for D3D11): a drawer puts a
// `#define KIND_...` in front, splices `rshaders.LIGHTING_GLSL + rshaders.SHAPES_GLSL` in at `SHAPES_MARKER` of the GLSL and
// `rshaders.LIGHTING_HLSL` at the `//R_LIGHTING` line of the HLSL (the file says what the material slots carry)
SHAPES_KARL2D_GLSL :: #load("shaders/shapes_karl2d.glsl", string)
SHAPES_KARL2D_HLSL :: #load("shaders/shapes_karl2d.hlsl", string)
SHAPES_MARKER :: "//R_SHAPES"
