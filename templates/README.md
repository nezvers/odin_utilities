# Templates

Copy a template into a new project folder, next to the libraries it imports (the relative imports are written for that layout).

To build the templates here, in place, three directory junctions are needed (`game_math` imports `thread_lanes`) (they are git ignored, create them once per clone):

```bat
mklink /J templates\karl2d <absolute path of odin_utilities\karl2d>
mklink /J templates\game_math <absolute path of odin_utilities\game_math>
mklink /J templates\thread_lanes <absolute path of odin_utilities\thread_lanes>
```

`library/` is the skeleton of an odin_utilities library (core, glue, tests, `demo_common`, both demos), see its README. It imports `../../demo_kit` and `../../karl2d`, so it needs a third junction:

```bat
mklink /J templates\demo_kit <absolute path of odin_utilities\demo_kit>
```
