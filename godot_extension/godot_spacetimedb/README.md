# godot_spacetimedb

## Build and run

Run from this folder.

```sh
odin run ../tool/build -- . <project> --release --import               # the extension and its .gdextension file into a Godot project
odin test godot_test -strict-style -vet                                # needs Godot 4.4 in PATH and a SpacetimeDB server
odin run tool/generate -- --server 127.0.0.1:3000 --database chat --out <project>/db.gd      # a typed GDScript API for a database
odin test gdscript -strict-style -vet                                  # the generator
odin run tool/export -- <folder>                                       # the arena as a game that can host
```

A Godot 4 GDExtension written in Odin (a sub library of `odin_utilities/gdextension`) that connects a game to a SpacetimeDB database (`odin_utilities/spacetimedb`). GDScript gets a class, `SpacetimeDBClient`, that it polls from `_process` (or its Node flavour `SpacetimeDBClientNode` that polls itself and emits signals): no thread, no callback from the network into Godot.

```gdscript
var client := SpacetimeDBClient.new()
client.open("127.0.0.1", 3000, "chat", "")           # port 443 means TLS; the last argument is a saved token ("" makes a new identity)
client.subscribe("SELECT * FROM person")

func _process(_delta):
    client.poll()
    while client.next_event():
        match client.event_kind():
            1: print("connected as ", client.event_text())                       # CONNECTED: our identity
            2: print("insert ", client.event_table(), " ", client.event_row())   # INSERT: the BSATN of the row as hex
            3: print("delete ", client.event_table(), " ", client.event_row())   # DELETE (an update is a DELETE and an INSERT)
            4: print("subscribed")                                               # SUBSCRIBED
            5: print("reducer ", client.event_request(), client.event_ok(), client.event_text())
```

Calling a reducer: `client.call_reducer("add", args_hex)` where `args_hex` is the BSATN of the arguments in hex (`StreamPeerBuffer`: `put_u32(len)` and the bytes for a string, `data_array.hex_encode()`). Rows are hex too: `row.hex_decode()` gives a `PackedByteArray` that a `StreamPeerBuffer` reads (little endian, as BSATN is).

| Method | |
|---|---|
| `open(host, port, database, token) -> bool` | connects; `token()` has the token to keep |
| `close()`, `is_open() -> bool`, `error() -> String` | |
| `subscribe(query) -> int` | one query per call; the request id, 0 when it could not be sent |
| `call_reducer(name, args_hex) -> int`, `call_reducer_bytes(name, PackedByteArray) -> int` | the request id, 0 when it could not be sent |
| `poll() -> int` | reads the network, returns how many events there are (and reconnects when the socket was lost) |
| `next_event() -> bool`, `event_kind()`, `event_request()`, `event_ok()`, `event_table()`, `event_row()`, `event_text()`, `event_row_bytes() -> PackedByteArray`, `event_old_row_bytes()` | the events of the last poll |
| `cache_table(table, key_size) -> bool`, `row_count(table) -> int`, `get_rows(table) -> Array`, `get_row(table, key) -> PackedByteArray` | the rows kept by the client, see below |

Event kinds: 1 CONNECTED, 2 INSERT, 3 DELETE, 4 SUBSCRIBED, 5 REDUCER, 6 SUBSCRIPTION_ERROR, 7 DISCONNECTED, 8 RECONNECTED, 9 UPDATE (see `client.odin`).

### Rows kept by the client
`cache_table("person", 8)` before subscribing and the client keeps the rows of that table, so a script has no copy of its own. The second argument is the bytes of the primary key at the start of a row (a `u64` id: 8, an `Identity`: 32); 0 when the table has none or the key is not first or varies in size (a `String`).

- A changed row of a table with a key comes as one UPDATE: `event_row_bytes()` is the new row, `event_old_row_bytes()` the old one (Node: `row_updated(table, old, new)`). Without a key it stays a DELETE and an INSERT.
- `get_rows(table)` is every row as a `PackedByteArray`, `get_row(table, key)` the one with that key (empty when there is none; the key is the whole row without a key size).
- A row that two subscriptions match is kept and reported once.
- On a reconnect the rows are forgotten and come again as INSERT.
- Room for 32768 rows, 4 MB and 64 tables; what does not fit is reported once as a SUBSCRIPTION_ERROR.

### The Node flavour: signals instead of polling (`SpacetimeDBClientNode`)
The same class (same methods: `open`, `subscribe`, `call_reducer`, ...) as a Node. Add it to the tree and it reads the network every frame by itself and tells the script with signals; it closes when it leaves the tree. Do not call `poll()` or `next_event()` on it.
```gdscript
var client := SpacetimeDBClientNode.new()
add_child(client)
client.row_inserted.connect(func(table: String, row: PackedByteArray) -> void: ...)   # BSATN bytes of the row
client.subscribed.connect(func(request: int) -> void: client.call_reducer_bytes("add", bytes))
client.open("127.0.0.1", 3000, "mygame", "")
client.subscribe("SELECT * FROM person")
```
Signals: `connected(identity)`, `row_inserted(table, row)`, `row_deleted(table, row)` (an update is a delete and an insert of the same key), `row_updated(table, old, new)` (cached tables), `subscribed(request)`, `reducer_result(request, ok, error)`, `subscription_error(text)`, `disconnected(text)`, `reconnected` (the rows of the subscriptions come again: clear what you keep).

## A typed API from the schema
The calls above pass bytes. `tool/generate` writes a GDScript for one database, from a running server (`--server`, `--database`) or a saved schema (`--schema file.json`, version 9), so a script uses names and values:

```gdscript
const Db := preload("res://db.gd")

Db.subscribe_all(client)                                                # every public table and view
Db.create_player(client, "Ada", 3, ["a"])                               # a reducer; the request id
Db.spawn_unit(client, Db.TeamData.BLUE, position)                       # position: a Db.PositionData
var row = Db.decode_row(client.event_table(), client.event_row_bytes())  # on an INSERT or DELETE: a Db.PlayerData, row.name, row.level
```
With the Node flavour: `client.row_inserted.connect(func(table, bytes): var row = Db.decode_row(table, bytes))`.

The script knows the keys of the tables, so the kept rows need no sizes:

```gdscript
Db.cache_all(client)                                                    # before subscribing: updates are one event from here
var people = Db.get_rows(client, "player")                              # Array of Db.PlayerData
var ada = Db.find_player(client, 7)                                     # by the primary key; null when there is none
```
A view has a `find_` when the module gives it a key (from a saved schema that needs `--schema-v10 file.json` too; `--server` fetches both).

| In the schema | In the script |
|---|---|
| a struct `Player` | `class PlayerData` with its fields, `from_bytes`, `encode` |
| an enum `Team` without values | `enum TeamData { RED, BLUE }`, a field of it is an `int` |
| an enum with values `Shape` | `class ShapeData`: `tag` (`ShapeData.CIRCLE`), `value`; `ShapeData.of(tag, value)` |
| integers, floats, `String` | `int` (a `u64` above the signed range wraps), `float`, `String` |
| `Identity`, 128 and 256 bit values, `Vec<u8>` | `PackedByteArray` |
| other vectors, options | `Array`, the value or `null` |
| `Timestamp`, `TimeDuration`, `ScheduleAt` | `int` microseconds, `ScheduleAt` |

A field, argument or reducer whose name GDScript already uses gets a `_` behind it (`class_`, `get_`). Lifecycle and scheduled reducers have no function, and procedures are not generated (the client cannot call them yet). Generate again when the module changes.

## Build and test
- `odin run ../tool/build -- . <project> --release --import` builds `<project>/bin/godot_spacetimedb.dll` (Linux `libgodot_spacetimedb.so`, macOS `.dylib`) and writes `<project>/godot_spacetimedb.gdextension` (Godot 4.4 or newer). The library is for the system that builds it: run it on each system you ship to, into the same project, and Godot's export takes the one of the platform. Built and tested on Windows and Linux (x86_64); macOS is compile checked only.
- `odin test godot_test -strict-style -vet` builds the extension, starts a SpacetimeDB server with the Odin test module and runs `test_project/test.gd` in headless Godot (`godot` in PATH; skipped without it or without `odin run spacetimedb/tool/setup`). It also builds a new project with `tool/build`, exports it and runs the exported game (skipped without the export templates of Godot).
- `godot --headless --dump-extension-api --dump-gdextension-interface` writes the interface header (`gdextension.odin` follows it; keep the dump in `godot_api/`, git ignored).

## Host and join for any game (`SpacetimeDBLobby`)
The third class is the p2p side of ANY game whose world is a SpacetimeDB database: `SpacetimeDBLobby` starts the server of a host with YOUR module, makes an invite code (and a room name with the free relay), joins a host by a code, and gives the address where the game connects. A friend needs no server and no port forwarding: a guest reaches the host's database through a tunnel over the p2p link. The module and the name of the database are arguments; the game connects with `SpacetimeDBClient`.

```gdscript
var lobby := SpacetimeDBLobby.new()
var client := SpacetimeDBClient.new()
lobby.host(OS.get_user_data_dir() + "/server", "mygame", ProjectSettings.globalize_path("res://mygame.wasm"), "Ada", 0, 1)   # root folder, database, module file, name, port (0: 3000), flags
# or a guest:  lobby.join(code_or_room, "mygame", "Bob", 0)
func _process(_delta):
    lobby.update()                                                  # once a frame: the link, the tunnel, the stages
    if lobby.is_ready() and not client.is_open():                      # a host at once, a guest when the tunnel is open
        client.open(lobby.endpoint_host(), lobby.endpoint_port(), lobby.database(), "")
    # ... client.poll() and the events, as in the first section
```
| Method | |
|---|---|
| `connections()` | an Array of `{name, path, ping}`, one per friend that is connected (a guest: the host). `path` is `lan` (same network), `direct` (over the internet) or `relay`; `ping` is the round trip in ms, `-1` until it is measured, and includes the wait for each side's next `update` |
| `input_delay()` (`ArenaClient`) | ms from sending a direction until the database answers, `-1` until measured; the arena draws its own player ahead by it |
| `set_relays(names, public_too)` | relays of your own instead of the public ones, see below |
| `set_server_folder(folder)` | where the two programs of the server are, for an exported game that ships them ("": the built ones of the library) |
| `host(root, database, module, name, port, flags) -> bool`, `join(code, database, name, flags) -> bool`, `leave()` | a host starts its server (a second or two); `error()` says why a call failed; close the client before `leave()` |
| `update()`, `is_ready()`, `failed()`, `endpoint_host()`, `endpoint_port()`, `database()` | once a frame; where the game connects |
| `invite()`, `room()`, `reply()`, `needs_reply()`, `relay_ready()`, `accept_reply(text) -> bool`, `guests()`, `notice()`, `stage()` | the codes: a host gives out the invite (or the room name with the relay); a guest of an invite with no relay sends its reply back and the host accepts it. `stage()`: 0 idle, 1 gathering, 2 relay, 3 finding a room, 4 ready, 5 connected, 6 failed |
| `code_kind(text)` (0 empty, 1 not a code, 2 invite, 3 reply, 4 room), `code_from(text)` | what a pasted text is, before anything starts |

### Your own relay
With the free relay flag the traffic of players who cannot reach each other goes through Tailscale's public relays, which are not yours to count on. `set_relays("derp.example.com, other.example.org:8443", false)` before `host` and `join` (the same list in both) takes relays of your own instead:

- A host tries all of them at once (at most 8) and takes the first that answers. The invite code names it, so a guest with a code needs no list.
- A room name carries a number above 100, the place of the relay in the list: a guest who joins by room name needs the same list in the same order.
- None answers: with `public_too` a public relay is taken; else the host has no relay (`notice()` says so) and a friend sends back a reply code.
- A relay of your own is not replaced by another while a game runs; when it goes down, players who connect through it wait for it.

A relay is Tailscale's open source `derper` on a server with a public address and a domain name (it needs ports 443 and 80 and gets its certificate itself): `go install tailscale.com/cmd/derper@latest`, then `derper --hostname=derp.yourdomain.example`, and the game says `set_relays("derp.yourdomain.example", false)`. It accepts anybody by default.

`SpacetimeDBLobbyNode` is the same class as a Node: add it to the tree and it updates itself every frame (no `update()` call) and leaves when it leaves the tree; `arena_project/test_lobby_node.gd` reacts to the signals only.

Signals (emitted by `update()`): `became_ready`, `became_failed(error)`, `guest_joined(count)`, `guest_left(count)`.

Flags: 1 invite for friends (a host), 2 free relay (a friend joins with the room name or the one code, even behind strict NATs), 4 public address with STUN (needs the internet), 8 loopback (two programs on one computer). The same thing for Odin programs is `spacetimedb/session` (`Lobby`, `Host`, `Guest`). `arena_project/test_lobby.gd` shows it with a module that is not the arena.

## Example: the arena game (`ArenaClient`)
`arena_example/` is a complete small game on those parts, not part of the generic API (drop the package and its line in `entry.odin` to leave it out): the arena of `spacetimedb/arena` (move, pick up coins, a scoreboard). `ArenaClient` adds what the arena knows to a lobby: its database and module, the game client (the rows of `player` and `coin`, smoothing, input) and a packed `snapshot()` of the field. `arena_project/` is the Godot project (`main.gd`: start screen, code form, connection steps, scoreboard, the field).

```gdscript
var arena := ArenaClient.new()
arena.host("Ada", OS.get_user_data_dir() + "/arena_server", 0, 1, "")      # name, folder of the server, port, flags (as above), module ("": the built one)
# or:  arena.join(code_or_room, "Bob", 0)
func _process(delta):
    arena.update(int(delta * 1000))          # the lobby, the game client and the smoothing
    arena.set_input(dx, dy)                  # -1, 0 or 1
    var snapshot := arena.snapshot()         # PackedByteArray: players (smoothed), coins, speed boosts and whether this player is boosted, layout at the top of arena_example/arena.odin
```
`ArenaClientNode` is the same class as a Node (it updates itself, no `update` call) with the signals `phase_changed(phase)`, `guest_count_changed(count)` and `failed(error)`; `arena_project/test_arena_node.gd` uses it.

`ArenaClient` has the lobby methods above (`phase()` 0 idle, 1 connecting, 2 playing, 3 failed; `game_phase()` 0 closed ... 3 playing, 4 lost; `waiting_ms()`).

Two windows on one computer or two computers: `godot --path arena_project -- host` prints the invite, `... -- join <code>` joins (and prints the reply when the host used no relay: paste it in the host window); `--relay`, `--internet`, `--port=N`. `solo` plays alone. To try two programs without anybody at them (also with `--headless`): `--bot` walks to the coins and prints what that side sees, `--seconds=N` leaves after that much play, `--codes=<folder>` hands the invite and the reply over as files (`invite.txt` of the host, `reply.txt` of the guest, copied to the host's folder when the two are on different computers). The project needs the built library in `arena_project/bin` (`odin build . -build-mode:dll -out:gdextension/godot_spacetimedb/arena_project/bin/godot_spacetimedb.dll`) and `odin run spacetimedb/tool/setup` for the server and the modules. The tests (`godot_test`) play host and guest in one headless process, once with the arena and once with the `basic` module through the generic classes.

### Moving without waiting for the server
SpacetimeDB sends your input to the database and the result back: a player that is drawn only from its row moves after that round trip (75 to 90 ms measured between a home network and a phone, plus the step of the server), which is felt. Nothing does this for a game by itself, so the arena does it for its own player, and a game of yours needs its own version for how it moves:

- draw your player at the position of its row plus what you held during the delay that the row does not show yet, and move it at once on a press;
- measure the delay from a reducer call until its answer (`input_delay()`);
- leave a difference of a few units alone while nothing is held, else the dot is seen to slide back after a tap (the server moves in steps);
- smooth the other players towards their rows.

The code is `GameSmooth` in `spacetimedb/arena/game/game.odin`. It is for steady movement and repeats the speed and the walls of the module; the server still decides everything else (a coin is taken a moment after your dot touches it).

### Export it
`odin run tool/export -- <folder>` exports the arena for the system it runs on (needs the export templates of Godot and `odin run spacetimedb/tool/setup`): the game, and `server/` beside it with `spacetimedb-cli`, `spacetimedb-standalone`, the module and the license of SpacetimeDB. Give away the whole folder (about 135 MB of it is the server). The exported game hosts only with that folder; joining needs none of it. SpacetimeDB is under the Business Source License, not an open source one: read `server/LICENSE-SpacetimeDB.txt` before you publish a game with it.

For a game of your own the same parts are `set_server_folder(folder)` of `SpacetimeDBLobby` (and `ArenaClient`) and a module that is a real file, both in a folder beside the executable (`OS.get_executable_path().get_base_dir()`): a pack of a game can hold neither a program to run nor a file for the extension to read.

Limits and the list of what comes next: TODO.md.
