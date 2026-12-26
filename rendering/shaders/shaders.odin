package render_shaders

// The shader text every GPU drawer of the repository shares, as constants to put in front of a drawer's own code (or splice in at a marker of its file):
// the lighting arithmetic of the official Box3D samples (Cook-Torrance sun term, AgX tone map, Preetham sky, the 16 tap 7x7 shadow kernel). GLSL 3.30 /
// ES 3.00 for raylib, Karl2D's GL and WebGL 2 backends; HLSL for Karl2D's D3D11 backend. Imports nothing.

LIGHTING_GLSL :: #load("lighting.glsl", string)
LIGHTING_HLSL :: #load("lighting.hlsl", string)
// Ground truth ambient occlusion as full screen passes (`r_gtao_prefilter`, `r_gtao_main`, `r_gtao_denoise`; the drawer defines the reads, see the file)
AMBIENT_OCCLUSION_GLSL :: #load("ambient_occlusion.glsl", string)
AMBIENT_OCCLUSION_HLSL :: #load("ambient_occlusion.hlsl", string)
