# vector_font

## Build and run

Run from this folder (`cd vector_font`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet                                                                  # tests
odin run demo_raylib                                                                            # demo on raylib
odin run demo_karl2d                                                                            # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin run tool/bake -- font.ttf out.atlas [--method scanline] [--range 32 126] [--text "words"]
odin run tool/measure_bench -o:speed
odin run tool/preview
odin run tool/preview_karl2d
odin test demo_common -strict-style -vet                                                        # demo scripts, headless
```

<img src="demo_common/captures/karl2d/rich_later.png" alt="Rich text demo: styles, colors and animated effects (Karl2D)." width="480">

Vector fonts drawn from their outlines at any size. Two GPU methods that you pick per atlas, and an exact CPU rasterizer that is also the reference the GPU methods are tested against.

| Method | Idea | Cost |
|---|---|---|
| `.SLUG` | Eric Lengyel's Slug: the curves of a glyph are sorted into horizontal and vertical bands; a pixel looks at the curves of its two bands and counts where a ray to the right and a ray upwards cross them | a few curves per ray, exact roots |
| `.SCANLINE` | The Scanline Sweeper (Rook & Possum): a pixel adds up the signed area that every monotonic curve sweeps to the right inside of it; no winding numbers, no glancing hits | the curves of a stripe, plain arithmetic, anti-aliasing is the area itself |

Neither needs a texture of glyph pictures: text is sharp at 8 pixels and at 800, under scale, and with no mip levels. Hinting is not applied (the methods work from the outline).

```
vector_font/
├── font.odin          Font (the file is read in the bytes you give, nothing is copied), metrics in em units, glyph advance and kerning, Method
├── sfnt.odin          the font file: .ttf, .otf, .ttc collections, the character map, advances, kerning (kern and GPOS pairs)
├── truetype.odin      TrueType outlines (glyf, composites), read straight into the curves of the caller
├── cff.odin           PostScript outlines of OpenType (CFF, also CID keyed): the charstring interpreter on a fixed stack
├── outline.odin       the outline of a glyph as quadratic Bezier curves (cubics are cut, lines get a middle point), monotonic pieces
├── raster.odin        exact coverage of a pixel on the CPU: CurveSweepArea, CurvesCoverage, CurvesRasterize
├── atlas.odin         the glyph data for the GPU in one array of 4 float texels: baked when a glyph is first asked for, dirty rows for the upload
├── slug.odin          the Slug data and SlugCoverage (the CPU model of the pixel shader)
├── scanline.odin      the Scanline Sweeper data and ScanlineCoverage
├── layout.odin        text to quads: advance, kerning, new lines, tabs, wrapping at spaces, TextMeasure
├── shaders/           GLSL 330 for raylib and for Karl2D (its shader compiler makes what each backend needs), for both methods
├── glue_raylib/       font_raylib: Renderer (shader + float texture), DrawText
├── glue_karl2d/       font_karl2d: Renderer, DrawText (Direct3D 11, OpenGL and WebGL 2)
├── demo_common/       the demo `vector_font`: both methods side by side at six sizes, scaled with the keys; text.odin is the hook for the framework
├── demo_raylib/, demo_karl2d/   `odin run demo_raylib`, `odin run demo_karl2d`
└── tool/preview/, tool/preview_karl2d/   a window with both methods, `-- --shot out.png` saves a picture and exits
```

## Use

```odin
face: font.Font
font.FontInit(&face, #load("Roboto.ttf"))                    // the bytes have to live as long as the font

texels := make([]f32, 4 * font.ATLAS_WIDTH * 32)             // 4096 x 32 texels = 8 MB: thousands of glyphs
slots := make([]i32, face.glyph_count)
atlas: font.Atlas
font.AtlasInit(&atlas, &face, .SLUG, texels, slots)          // .SCANLINE for the other method

renderer: font_raylib.Renderer                               // or font_karl2d.Renderer
font_raylib.RendererInit(&renderer, &atlas)                  // after the window exists
font_raylib.DrawText(&renderer, "Hello", {20, 100}, 32, rl.WHITE)    // the baseline starts at (20, 100), 32 pixels to the em
```

- Everything is in em units (the em square is 1 by 1, y up, the baseline at 0): `FontAdvance`, `FontKerning`, `FontGlyphBox`, `FontLineHeight`, and `TextMeasure(&face, text, pixels_per_em)` give the size of a text.
- `TextQuads(&atlas, text, origin, pixels_per_em, vertices)` is what the glue calls: six vertices per visible glyph (position in pixels, coordinates in the em square, slot of the glyph). `TextOptions` has `wrap_width`, `line_spacing`, `tab_columns`. A different framework needs only a shader and a draw of these quads (the glue is about 100 lines).
- No hidden allocations: the atlas array, the slot table and the vertex buffer of a renderer are yours (`RendererInit(&renderer, &atlas, make([]font.TextVertex, 6 * 2048))`), a glyph is baked when it is first asked for. A glyph has at most `ATLAS_MAX_CURVES` curves.
- The glue makes one float texture as tall as the array (`AtlasCapacityRows`) and uploads the rows that changed (`AtlasTakeDirty`). The slot of a glyph travels in the red and green bytes of the vertex color and the index of its color in the blue one (the colors are a palette row of the texture, `AtlasColor`), so text of any number of colors is one batch.
- `DrawText` draws at once; with `renderer.deferred = true` it adds to the batch and `RendererFlush` draws it, so a program that draws other things in between flushes first to keep the order.
- An atlas that is full is cleared and filled again (`AtlasClear`, after the batch was drawn), a palette that is full the same (`AtlasClearColors`): the text keeps working with more glyphs than the atlas holds at once, at the cost of baking them again.
- `TextOptions`: `rotation` (radians, clockwise, around the origin of the text), `snap_to_pixels` (the baseline and every glyph start on a whole pixel: the outlines are not hinted, and this keeps the stems of a line alike), `wrap_width`, `line_spacing`, `tab_columns`. `renderer.weight` is an exponent on the coverage (under 1 makes light text on a dark ground heavier). The shaders take the size of a pixel in the em square from the derivatives of the coordinates, so a turned quad is anti-aliased right.

## Batching, one draw, vertex buffers
- **Batch:** `renderer.deferred = true` (or `RendererBegin` ... `RendererEnd`) makes `DrawText` and `DrawRich` only collect; `RendererFlush` draws everything in one call. Text of any number of colors shares the batch (palette). A program that draws other things in between flushes first, so the order stays right: the `immediate_ui` glue does it for you (a shape, a clip or the end of `UiRender` flushes the text).
- **One draw of your own list:** `font.TextQuads(...)` and `font.RichDraw(...)` write plain vertices into your array; `RendererDraw(&renderer, vertices[:count])` draws that list with one call. Build it once and draw it every frame, or build many strings into one list and draw them together.
- **Retained mesh:** `TextMeshCreate(&renderer, vertices)` / `TextMeshDraw(&renderer, mesh, offset)` / `TextMeshDestroy`. On raylib this is a real vertex buffer of the GPU (one draw call, no work for the CPU per frame, and the mesh moves with an offset); Karl2D has no vertex buffers of its own, so there a mesh is your list replayed through its batch (the same calls, so a program runs on both).
- **Baking from your side:** `AtlasBakeRange`, `AtlasReserveText`, `AtlasBakeAll` fill the atlas before the first frame, `AtlasWrite` / `AtlasRead` keep and restore it (a file, an embedded asset; the font is still needed for the layout), `AtlasClear` starts again. `odin run tool/bake -- font.ttf out.atlas [--method scanline] [--range 32 126] [--text "words"]` makes a file, `TextSystemUsePrebaked(&system, bytes)` loads it.

## Bold and italic: families
An atlas holds up to four faces that share its texture, palette and batch: `AtlasInit` takes the regular font and `AtlasAddFace(&atlas, 1, &bold_font, slots)` (1 bold, 2 italic, 3 bold italic) adds the others, so a text that mixes them is still one draw call. Plain text picks a face with `TextOptions.face`; rich text (`[b]`, `[i]`) picks it from the style, with `RichLayout(&rich, &atlas.faces, size)` measuring every glyph with the metrics of its own face. A face that is not in the family is made from the regular one: bold is the glyph struck twice, italic a slant, and a bold italic uses the bold or the italic face for half of it. A character that a face lacks but the regular face has is drawn with the regular face. `TextSystemAddFace(&system, 1, bytes)` does it for a `TextSystem` and `TextSystemRemoveFace` frees the place for another font; `AtlasWrite` / `AtlasRead` keep every face. The demo `rich` uses JetBrains Mono (OFL, `assets/fonts/jetbrains_mono`) in all four faces.

## Missing characters
A character that the font does not have is drawn as a **box with a cross in it** (`GlyphMissing`, a glyph of the library) in `TextOptions.missing_color` (magenta unless told otherwise), never as a space or as the empty missing glyph that some fonts have. `TextQuads` and `RichText.missing` count them, `FontHasGlyph` and `FontCountMissing` ask beforehand: a test of a UI string can assert that there are none, and a person sees one at once.

A second font can draw them: `FontCoverMake(bytes)` says what a font has characters for, `FallbackNeeded(first, second, text)` whether the text needs the second one, and `FallbackNext` cuts the text into runs with the size and the offset that put both fonts on one baseline (`fallback.odin`, with an example; `immediate_ui` draws the fallback font of a skin with it). It works for plain text in one line, with any way to draw the two fonts.

## Rich text (the effects of Godot's RichTextLabel)
```odin
rich: font.RichText
font.RichInit(&rich, glyphs[:], styles[:], lines[:])                     // your arrays
font.RichParse(&rich, "[b]Bold[/b] [color=#ff8800]orange[/color] [wave amp=6 freq=4]wavy[/wave]")
font.RichLayout(&rich, &face, 24, 400)                                    // 24 pixels to the em, wrapped at 400
font_raylib.DrawRich(&renderer, &rich, {20, 20}, seconds)                 // every frame with the time
```
Tags: `[b] [i] [u] [s]`, `[color=#rrggbb|name]`, `[bgcolor=..]`, `[size=28]`, `[outline size=2 color=..]`, `[shadow x=2 y=2 color=..]`, `[center] [right]`, the effects `[wave]`, `[shake]`, `[rainbow]`, `[fade]`, `[pulse]`, `[tornado]` and your own (`RichCustomEffect{name, apply}`: a proc that changes the offset, rotation, scale, color, alpha of a glyph from its index, its place in the tag and the time). `RichDrawOptions.typewriter` with `visible_characters` shows the first glyphs only. Bold is the glyph struck twice, italic a slant, outline and shadow are copies of the glyph, underline, strike-through and backgrounds are rectangles of the solid glyph: all of it in the same batch, with no extra data. A tag that is not known is shown as written and counted (`unknown_tags`). The rich text is made of your arrays (no allocation) and `RichDraw` writes plain vertices, so `RendererDraw` and meshes work with it as well. See the demo `rich`.

## For a user interface
`font_raylib.TextSystem` / `font_karl2d.TextSystem` bundle the face, an atlas, a renderer and their memory (`TextSystemInit(&system, bytes, .SLUG)`, the allocator is yours) and place text by a **box**: `TextSystemDraw(&system, text, top_left, line_height, color)` and `TextSystemMeasure(&system, text, line_height)`, where the size is the height of the line (`font.TextBox` gives the pixels to the em and the baseline for it). The `immediate_ui` library uses it through `PainterUseVectorText`; `demo_kit` can run every demo with it (`-define:DEMO_VECTOR_TEXT=slug`).

## What is tested
`odin test .` (31 tests): the parser against stb_truetype, which it is a port of (every glyph of the fonts in `assets/fonts` gives the same curves to the last bit, the same advance and box, every character the same glyph, the pairs the same kerning; `FONT_TEST_FILES=a.otf;b.ttc` compares more files, 38 fonts of 25 files were: CFF, CID keyed CFF, collections, symbol fonts), bytes that are not a font and cut or damaged files (nothing is read outside of the bytes), the outline against the bitmap of stb_truetype and against a grid of points on the flattened curves, the data of each method read back by its CPU model against the exact coverage (Slug: mean difference under 4 of 255; the Scanline Sweeper: under 0.5, also at 7 pixels where a pixel reaches over two stripes), the atlas (baked once, dirty rows, full), the layout. `odin test demo_common` plays the script of the demo headless; the screenshots of both frameworks are in `demo_common/captures` (`odin run ../demo_kit/tool/captures -- vector_font`, `-- --karl2d font`).

## Speed of measuring text
`TextMeasure` of ASCII text is about 1 ns a character (Inter and Fira Code, 13 px; 70 before the tables), 3 with a wrap width: `FontInit` fills the glyph and the advance of the 128 ASCII characters and the kerning of
their pairs is a table of 128 x 128 numbers made a row at a time on first use (34 KB per `Font`, so a `TextSystem` is 500 KB and `ui_raylib.Fonts` 300 KB: keep them on the heap or global, not on the stack; `FontKerningWarm` fills the table, for a Font that several threads measure). The same tables serve
`TextQuads` and `AtlasReserveText`. Bad UTF-8 is one missing glyph per bad part (`simd_utils.Utf8Next`, the maximal subpart rule of the standard). `odin run tool/measure_bench -o:speed`
prints the numbers and what the plain procedures cost one by one.

## Credits and licenses
- The Slug method: Eric Lengyel, *GPU-Centered Font Rendering Directly from Glyph Outlines*, JCGT 6(4), 2017. The patent is dedicated to the public domain; the reference shaders (https://github.com/EricLengyel/Slug) are MIT licensed, Copyright 2017 by Eric Lengyel, and the Slug shaders of this library are translations of them to this data layout: credit is given here and in the shader files.
- The Scanline Sweeper: Scuff3D Rook, *The Scanline Sweeper: A Glyph Rendering Algorithm*, Rook & Possum, 2026. The shaders and the CPU code here are written from the description in the paper and do not copy its listings (which are under the Mozilla Public License 2.0); the Unreal plugin that uses it (https://github.com/nicholas477/ScanlineFontRenderer) is a reference checkout only.
- The parser of the font file (`sfnt.odin`, `truetype.odin`, `cff.odin`) is a port of stb_truetype v1.28 (Sean Barrett / RAD Game Tools, public domain / MIT), made from the Odin port in Karl2D (`karl2d/opentype`, Karl Zylinski) and changed to write curves into a caller buffer with no allocation. The library itself needs no C code; `vendor:stb/truetype` is only the second opinion of the tests.
