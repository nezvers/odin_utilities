# render_shaders

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from rendering/shaders
```

The shader text the GPU drawers share, as string constants: `LIGHTING_GLSL` (GLSL 3.30 / ES 3.00: raylib, Karl2D GL and WebGL 2) and `LIGHTING_HLSL` (Karl2D D3D11), the same arithmetic in both. From the official Box3D samples: the Cook-Torrance sun term (`brdf_evaluate`, GGX, Smith, Schlick), AgX (`r_tonemap(hdr, (exposure, saturation))`), the Preetham sky (`preethamSky`) and the 16 tap 7x7 shadow kernel (`r_shadow_pcf`, `r_shadow_origin`), which is compiled when the drawer defines `R_SHADOW_TAP` (one hardware compare of its depth texture) before the text. The image based light of `rendering/lighting` `EnvironmentBake` (`r_ibl(N, V, base_color, metallic, roughness)`: SH diffuse plus the split sum specular, with `r_ibl_level`, `r_ibl_specular`, `r_ibl_irradiance`, `r_ibl_brdf`) is compiled when the drawer defines `R_IBL_TEXEL(p)` as a texel fetch of the atlas.

`AMBIENT_OCCLUSION_GLSL` / `AMBIENT_OCCLUSION_HLSL`: the passes of XeGTAO (`common/xe_gtao_common.glsl` of the official samples) as fragment functions, since GL 3.3, WebGL 2 and the Karl2D layer have no compute shaders: `r_gtao_prefilter(p, level)` (one depth level from the one above), `r_gtao_main(p)` (the noisy visibility and the packed edges), `r_gtao_denoise(p, final_apply)`. `AmbientOcclusionSettingsHead(buffer, row2, row3, hlsl)` writes the settings rows as constants of a program (`R_GTAO_SETTINGS`), to put in front of a main pass. The drawer defines `R_GTAO_U(i)` (the rows of `rlight.GtaoConstants`), `R_GTAO_DEPTH(level, p)` (a texel of the linear view depth, the sky as 1e9), and for the denoise `R_GTAO_TERM(p)` and `R_GTAO_EDGES(p)`. A target whose rows go up gives the picture mirrored, which the passes do not mind: the normals they build from depth are turned toward the eye.

```odin
fragment := strings.concatenate({head, "#define R_SHADOW_TAP my_tap\n", my_tap_source, rshaders.LIGHTING_GLSL, my_main})
```

Used by box3d_physics (both glues). Part of the [rendering](../README.md) collection.
