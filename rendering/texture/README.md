# render_texture

## Build and run

```sh
odin test . -strict-style -vet   # from rendering/texture
```

`TextureDecode` (8 bit PNG or JPEG into RGBA), `TextureBuildLevels` (the chain of smaller levels, 2 x 2 averages), `Texture.filter` (`.Smooth`, the default, or `.Nearest`: the one texel under the uv of the full size texture, square pixels, no smaller levels, for a retro look; `TextureSample` and `TextureSampleLod` honor it), `TextureSample` (bilinear, repeating), `TextureSampleLod` (trilinear between levels) and `TextureFootprintLod` (the level of a triangle from its uv area against its screen area). `TextureDestroy` frees the pixels and levels with the allocator they were made with.

Part of the [rendering](../README.md) collection.
