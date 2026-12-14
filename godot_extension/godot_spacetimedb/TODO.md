# godot_spacetimedb: what is left

A task starts with `(high)`, `(medium)` (the default) or `(low)`; `(later)` is parked. `odin run tool/todo -- godot_spacetimedb` prints the open ones.

- [x] A class `SpacetimeDBClient` (RefCounted) with open, subscribe, call_reducer, poll and the event getters; tested in headless Godot against a real server
- [x] Typed API from the schema: `tool/generate` writes a GDScript with a class per type and a function per reducer (`gdscript/`), so a script reads `player.name` and calls `Db.move_to(client, x, y)`
- [ ] (low) Procedures: `call_procedure` in the client and their functions in the generated script
- [x] `PackedByteArray` in both directions (`call_reducer_bytes`, `event_row_bytes`; the hex versions stay)
- [x] `SpacetimeDBClientNode`: polls itself, signals `connected`, `row_inserted(table, bytes)`, `row_deleted`, `subscribed`, `reducer_result`, `subscription_error`, `disconnected`, `reconnected`
- [x] The cache of `spacetimedb` inside the client (`cache_table`): UPDATE events with the old row, `get_rows`, `get_row`; the generated script has `cache_all`, `get_rows` and `find_<table>`
- [ ] (low) Row cache: `unsubscribe` in the client, and sizes a script can choose (32768 rows, 4 MB, 64 tables now)
- [x] Builds into a project with `godot_extension/tool/build` (Windows and Linux x86_64 tested) and an export check (`godot_test/export.odin`)
- [ ] (later) macOS: build, run and export there (only compile checked)
- [x] A sample Godot project that uses the extension: `arena_project/` is the arena game (host, join, play) on the class `ArenaClient`, tested headless with a host and a guest in one process (`godot_test`)
- [x] Host and join are generic: `SpacetimeDBLobby` + `SpacetimeDBClient` work with any module and database name (`spacetimedb/session` `Lobby`), the arena is an example on top
- [x] `SpacetimeDBLobby` signals: `became_ready`, `became_failed(error)`, `guest_joined(count)`, `guest_left(count)` (emitted from `update()`)
- [x] `SpacetimeDBLobbyNode`: the Node flavour of the lobby that updates itself
- [x] `ArenaClientNode`: the Node flavour of the arena (`phase_changed`, `guest_count_changed`, `failed`)
- [x] The arena between two windows and two computers (`--bot`, `--codes`): a desktop and a Linux handheld, either one hosting, with an invite and reply and with the room name of the free relay
- [ ] (medium) Export the arena as a game that can host: the module next to the project (`arena-odin.wasm`) and the server binary have to be real files beside the exported game, not paths inside its pack or the checkout
- [ ] (later) Play the arena by hand on two computers: how it feels (latency, smoothing, the code forms)
- [ ] (low) Run the SpacetimeDB server of a LAN game from the extension (`ServerStart` with `lan`)
- [ ] (low) Web export (`wasm32` GDExtension) once the websocket goes through the browser instead of a socket
