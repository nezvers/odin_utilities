# heightmap TODO

- (low) Lakes: a closed outline with one level, carved and asked like a river (`HeightmapRiverWater` for a lake), and rivers that join (a tributary ends on another river's path).
- (low) Parts finer than 4 x 4.
- (low) Levels of detail for big maps: a min/max pyramid for the ray cast.
- (medium) Compressed tile storage for streamed tiles: MTerrain's quadtree quantisation (blocks of 2, 4, 8, 16 bit or float heights chosen by an accuracy in metres, holes kept as a reserved value) fits `HeightmapTiles` files; it would sit in `chunk_store`'s files glue
- (low) A packed control word per cell (base and overlay material, blend, hole, navigation bits as in Terrain3D) next to `materials` for terrain painting; today a cell has one `u8` id
