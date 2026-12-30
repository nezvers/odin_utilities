# render_shaders

## Build and run

```sh
odin check . -no-entry-point -strict-style -vet   # from rendering/shaders
```

The shader text the GPU drawers share, as string constants: `LIGHTING_GLSL` (GLSL 3.30 / ES 3.00: raylib, Karl2D GL and WebGL 2) and `LIGHTING_HLSL` (Karl2D D3D11), the same arithmetic in both. From the official Box3D samples: the Cook-Torrance sun term (`brdf_evaluate`, GGX, Smith, Schlick), the tone curve (`r_tonemap(hdr, (exposure, saturation))`: Uchimura's GT curve then sRGB, or AgX with `-define:R_TONE_CURVE=agx`), the Preetham sky (`preethamSky`) and the 16 tap 7x7 shadow kernel (`r_shadow_pcf`, `r_shadow_origin`), which is compiled when the drawer defines `R_SHADOW_TAP` (one hardware compare of its depth texture) before the text. The image based light of `rendering/lighting` `EnvironmentBake` (`r_ibl(N, V, base_color, metallic, roughness)`: SH diffuse plus the split sum specular, with `r_ibl_level`, `r_ibl_specular`, `r_ibl_irradiance`, `r_ibl_brdf`) is compiled when the drawer defines `R_IBL_TEXEL(p)` as a texel fetch of the atlas.

`AMBIENT_OCCLUSION_GLSL` / `AMBIENT_OCCLUSION_HLSL`: the passes of XeGTAO (`common/xe_gtao_common.glsl` of the official samples) as fragment functions, since GL 3.3, WebGL 2 and the Karl2D layer have no compute shaders: `r_gtao_prefilter(p, level)` (one depth level from the one above), `r_gtao_main(p)` (the noisy visibility and the packed edges), `r_gtao_denoise(p, final_apply)`. `AmbientOcclusionSettingsHead(buffer, row2, row3, hlsl)` writes the settings rows as constants of a program (`R_GTAO_SETTINGS`), to put in front of a main pass. The drawer defines `R_GTAO_U(i)` (the rows of `rlight.GtaoConstants`), `R_GTAO_DEPTH(level, p)` (a texel of the linear view depth, the sky as 1e9), and for the denoise `R_GTAO_TERM(p)` and `R_GTAO_EDGES(p)`. A target whose rows go up gives the picture mirrored, which the passes do not mind: the normals they build from depth are turned toward the eye.

`OVERLAY_GLSL` / `OVERLAY_HLSL`: depth aware lines and points of the official samples (`overlays/line.glsl`, `point.glsl`): `r_overlay_vertex(corner, a, b, unit, view_proj, view, proj11, viewport, ...)` turns a corner (0 to 5) of a `projected.Overlay` into a screen space quad (thickness in pixels or world units, 1.5 pixels of anti-aliasing, ends cut at the eye), `r_overlay_fragment(frag, ..., color, mode, is_point, scene_z)` gives the premultiplied colour, hidden, dimmed to a quarter or dashed where the linear view depth of the scene (`scene_z`, 0 or less is the sky) is nearer. The GLSL drawer defines `R_OVERLAY_VERTEX` or `R_OVERLAY_FRAGMENT` before the text (fwidth does not compile in a vertex stage); in HLSL screen y goes down.

`HIGHLIGHT_GLSL` / `HIGHLIGHT_HLSL`: the outline of a selected body (`post/highlight_outline.glsl` of the official samples): `r_highlight_outline(px, size, thickness_px, color)` gives `color` to a pixel outside the mask that has a mask pixel at 1 to 4 pixels along an axis, else 0. The drawer defines `R_HIGHLIGHT_SELECTED(p)` (the linear view depth of the selected shapes at pixel `p`, cleared to 0 or the sky depth 1e8 and more) before the text.

`WORLD_TEXT_GLSL` / `WORLD_TEXT_HLSL`: labels in the world (`overlays/world_text.glsl` of the official samples): `r_text_vertex(corner, anchor, rect, uv, view_proj, view, viewport, uv_out)` places a corner of a glyph quad (`projected.TextGlyph`) at its label's anchor snapped to a whole pixel, the pen offset in pixels, upright on a flipped target too; `r_text_fragment(tap, color)` gives the premultiplied glyph over its fading halo from a tap of the atlas (red coverage, green distance). The GLSL drawer defines `R_TEXT_VERTEX` or `R_TEXT_FRAGMENT` before the text.

`SHAPES_GLSL`: the shapes of `rendering/scene` (the official samples' `shapes/cube.glsl`, `sphere.glsl`, `capsule.glsl`, `geom.glsl`): cubes, sphere and capsule impostors traced in a proxy box (`r_sphere_hit`, `r_capsule_hit`, depth written), world space triangles, the procedural ground grid, the shading `r_shade` (sun with shadows, sky light, ambient occlusion through `R_AO_TERM`) and the sky `r_sky`; `R_DEPTH_ONLY` makes the depth only variants (`R_OUT` the linear view depth). Put `LIGHTING_GLSL` in front of it. The HLSL copy and the Karl2D mains are rendering/glue_karl2d's `shapes_karl2d.glsl` / `.hlsl` (`SHAPES_KARL2D_GLSL`, `SHAPES_KARL2D_HLSL`, the GLSL taking this text at `SHAPES_MARKER`): change them together.

```odin
fragment := strings.concatenate({head, "#define R_SHADOW_TAP my_tap\n", my_tap_source, rshaders.LIGHTING_GLSL, my_main})
```

Used by box3d_physics (both glues). Part of the [rendering](../README.md) collection.
