# render_shaders

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from rendering/shaders
```

The shader text the GPU drawers share, as string constants: `LIGHTING_GLSL` (GLSL 3.30 / ES 3.00: raylib, Karl2D GL and WebGL 2) and `LIGHTING_HLSL` (Karl2D D3D11), the same arithmetic in both. From the official Box3D samples: the Cook-Torrance sun term (`brdf_evaluate`, GGX, Smith, Schlick), AgX (`r_tonemap(hdr, (exposure, saturation))`), the Preetham sky (`preethamSky`) and the 16 tap 7x7 shadow kernel (`r_shadow_pcf`, `r_shadow_origin`), which is compiled when the drawer defines `R_SHADOW_TAP` (one hardware compare of its depth texture) before the text.

```odin
fragment := strings.concatenate({head, "#define R_SHADOW_TAP my_tap\n", my_tap_source, rshaders.LIGHTING_GLSL, my_main})
```

Used by box3d_physics (both glues). Part of the [rendering](../README.md) collection.
