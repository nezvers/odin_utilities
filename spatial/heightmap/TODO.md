# heightmap TODO

- (medium) A `HeightmapTiles` helper (tile array, neighbour lookup, one sweep over all the tiles a shape meets) and tile streaming notes.
- (medium) Exact capsule and box contacts (penetration depth, normal) for a solver; today the capsule samples its axis and a box has the sweep only.
- (medium) Hydraulic erosion (water and sediment) next to the thermal one: river valleys, the shape the biome map lacks.
- (low) Holes (caves, tunnels) and a per cell material id, so a game can ask what it stands on.
- (low) Levels of detail for big maps: a min/max pyramid for the ray cast.
