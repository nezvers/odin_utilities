# heightmap TODO

- (medium) A sweep for a sphere or capsule along a move over the map (`HeightmapSphereSweep`, `HeightmapSphereSlide`): the resolve only pushes out of the ground at the end of a move.
- (medium) Hydraulic erosion (water and sediment) next to the thermal one: river valleys, the shape the biome map lacks.
- (low) Holes (caves, tunnels) and a per cell material id, so a game can ask what it stands on.
- (low) Levels of detail for big maps: a min/max pyramid for the ray cast.
