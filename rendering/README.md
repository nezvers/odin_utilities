# Rendering

## Build and run

Each piece is a package of its own with its own tests. From this folder (`cd rendering`):

```sh
odin test mesh -strict-style -vet
odin test texture -strict-style -vet
odin test camera -strict-style -vet
odin test software -strict-style -vet
odin test projected -strict-style -vet
```

The pieces for drawing meshes. Import only what you need; they build for the web (`js_wasm32`) and take no allocator of their own: the caller gives the buffers.

| Piece | What it is | State |
|---|---|---|
| [mesh](mesh/README.md) | the shared types: `Vertex` and `Part` (a range of indices with its material) | done |
| [texture](texture/README.md) | decode PNG and JPEG into RGBA, the chain of smaller levels, bilinear and trilinear sampling, the level of detail of a triangle | done |
| [camera](camera/README.md) | orbit camera: frame a box, orbit, zoom, pan, the screen directions | done |
| [projected](projected/README.md) | a draw list of flat lit screen space triangles, lines, points and labels, sorted far to near, with a `demo_kit` glue (`projected/kit`); what `box3d_physics` draws with | done |
| [software](software/README.md) | CPU rasterizer into a pixel buffer: depth buffer, flat or smooth shading, textures with mipmaps, normal maps, per part materials, edges | done |

The demo of the software renderer is the viewer of [meshoptimizer](../meshoptimizer/README.md). A GPU renderer would be glue per framework on top of the same `mesh`, `texture` and `camera`; there is none yet.