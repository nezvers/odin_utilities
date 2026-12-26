# Tilemap

## Build and run

Run from this folder (`cd tilemap`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/tilemap_edit_paint_end.png" alt="Tilemap demo: painting tiles into a tilemap (Karl2D)." width="480">

Designed to not allocate but work on provided slices. Meaning user can manage allocations or use predefined buffers.   
Very flexible and hackable API.    
To increase chance for more games including level editors I created common actions as demo examples that also helped me to bugfix the system.    


Provides `raylib` implementation and demo example for integration with drawing and data management.    

## TileID
Enum that is used as index in libraries abstractions.

## TileAtlas
Represents information about used texture. It holds 2D position slice.    

## Tile
Abstraction layer that represents tile. It holds ID slice for alternative tiles. ID can be mapped to other abstractions, but designed to map to TileAtlas texture positions.    

## Tileset
Abstraction layer that represents Tile collection. It holds slice of Tiles that can be accessed by using TileID.   

## Tilemap
Abstraction layer that represents a map layer. It holds slice of TileID that can be mapped to Tileset, Tile or TileAtlas.    

## Dual grid
Framework agnostic dual grid tiling (`dual_grid.odin`). Data tilemap stores what each cell is, a display tilemap (`DualGridInit`) is 1 cell bigger and shifted by half a tile, each display cell picks a tile from 4 surrounding data cells with `DUAL_GRID_MASK_TO_TILE`.    
Update with `DualGridUpdateTilemap` or `DualGridUpdateNeighbours`, draw display tilemap with usual `DrawTilemap`. Ported from Karl2D `dual_grid_tilemap` example.    

## Editing
Framework agnostic and basic tilemap editor functions that utilizes libraries functions and acts also as examples for your own editor.    

## Rand
Random number generator functions that give some control over generation and if needed determenistic results. Usable for random alternative tiles.    

## Raylib
Library itself is framework agnostic. Since Odin comes with Raylib the demo comes with several separate functionality examples using raylib.    
Library comes with Raylib implementation for drawing that are easily reproducible in your favorite framework.    

## Karl2D
Implemented glue code for `karl2d` and demo examples. It expects for Karl2D repository to be next to other libraries, like this Tilemap library.     

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
