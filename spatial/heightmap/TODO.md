# heightmap TODO

- (medium) Box sweeps over the map (spheres and vertical capsules sweep; the capsule is a stack of spheres a radius apart, which can sink 13 % of the radius into a sharp ridge between them: an exact capsule sweep would remove that).
- (medium) Hydraulic erosion (water and sediment) next to the thermal one: river valleys, the shape the biome map lacks.
- (low) Holes (caves, tunnels) and a per cell material id, so a game can ask what it stands on.
- (low) Levels of detail for big maps: a min/max pyramid for the ray cast.
