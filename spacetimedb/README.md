# spacetimedb

## Build and run

Run from this folder (`cd spacetimedb`); the commands for checking the whole repository are in the root [README](../README.md).

```sh
odin run tool/setup   # once: clones the references (untracked), downloads the server of the release, builds the test module
odin run arena/demo_karl2d
odin run arena/demo_raylib
odin test . -strict-style -vet                                                                                                       # tests
odin run arena/tool/schema
odin run tool/auth_live
odin run tool/build_module -- path/to/package out.wasm
odin run tool/generate -- --server 127.0.0.1:3000 --database chat --package game_data --library ../spacetimedb --out game/data.odin
odin run tool/session
```

SpacetimeDB (https://github.com/clockworklabs/SpacetimeDB) from Odin: set it up, run a server of your own, publish modules, connect clients, in a form a game or an application can adopt. SpacetimeDB is a
database that is also the server of an application: a *module* (a WebAssembly program) holds the tables and the *reducers* (the transactions) and runs inside of the database; a *client* connects by
websocket, *subscribes* to queries and receives the changes of the rows it asked for, and *calls reducers* to change them. This library is the Odin side of that, step by step:

| Step | State | Where |
|---|---|---|
| Setup: the references and the server, untracked | done | `setup.odin`, `tool/setup` |
| A server of your own, started and stopped from a program | done | `server.odin` |
| REST: identities, publish, delete, SQL, call, logs, schema | done | `rest.odin`, `http.odin` |
| BSATN and the websocket protocols v2 and v3 | done | `bsatn.odin`, `protocol.odin` |
| A client connection a game polls once a frame | done | `connection.odin`, `websocket.odin` |
| A session that is tested: server, module (Rust and Odin), two clients, rows, updates, an error, the log | done | `spacetimedb_test.odin`, `tool/session` |
| A client cache (the rows that are subscribed to, by table and key) and typed rows | done | `cache.odin` |
| Modules written in Odin (WebAssembly, the module ABI) | done (tables with keys and indexes, enum and struct columns, reducers, schedules, views, procedures, lifecycle, log) | `module/`, `tool/build_module` |
| Code generation from a schema (row types, reducer and procedure calls, views) | done | `codegen.odin`, `tool/generate` |
| The Godot GDExtension (a separate library) | done | `../godot_extension/godot_spacetimedb` |

## Quick start
```
odin run tool/setup        # clones the references (untracked), downloads the server of the release and its license, builds the test module (needs Rust for that step)
odin run tool/session      # starts a server, publishes a module, two clients subscribe and call a reducer, prints what they see
odin test .                  # the same checked by assertions (a few seconds; the session is skipped when the server or the module is not set up)
```
A library that builds on this one calls `spacetimedb.SetupRun(options)` from its own setup: the sources and the server are fetched once for all of them. The main repository of SpacetimeDB is vendored into this
library (`spacetimedb/SpacetimeDB/`, untracked: it is the source the protocol and the module ABI are written against, and what a build of the server for a platform without a release uses); the other references
are in `odin_utilities/references/` (ignored by a `.gitignore` of its own in the folder); `spacetimedb/bin/` (the server, the built modules) is ignored too.

## What a program does
```odin
server: spacetimedb.Server
spacetimedb.ServerStart(&server, {root = "run/server", port = 3100, in_memory = true})   // waits until it answers
defer spacetimedb.ServerStop(&server)

response: [8192]u8
_, token, _ := spacetimedb.IdentityCreate(server.endpoint, response[:])                 // an identity: keep the token, it is you next time
spacetimedb.DatabasePublish(server.endpoint, "chat", module_bytes, token, response[:])    // the .wasm of a module

connection: spacetimedb.Connection
spacetimedb.ConnectionOpen(&connection, {endpoint = server.endpoint, database = "chat"}, receive[:], message[:])
spacetimedb.ConnectionSubscribe(&connection, 1, {"SELECT * FROM message"})
// every frame of the game:
for {
    message, got := spacetimedb.ConnectionPoll(&connection, context.temp_allocator)
    if !got { break }
    // a SubscribeApplied has the rows now, a TransactionUpdate the inserts and deletes, a ReducerResult the answer to ConnectionCallReducer
}
```
A row is BSATN: `ReaderMake(RowListRow(list, i))` and the fields in the order of the table (`ReadString`, `ReadU32`, ...); the arguments of a reducer are written the same way with a `Writer`.

## A module in Odin
The server side is Odin too. `module/` (package `spacetimedb_module`) is the library of a module: you describe tables and reducers, the library exports what the database calls and imports what it offers (`module/abi.odin`).
```odin
people: module.Table

@(export)
__preinit__10_define :: proc "c" () { module.Define(define) }

define :: proc(m: ^module.Module) {
    people = module.TableAdd(m, "person", {{name = "name", type = .STRING}}, public = true)
    module.ReducerAdd(m, "add", {{name = "name", type = .STRING}}, add)
}

add :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    name: string = bsatn.ReadString(args)
    row: [256]u8
    writer: bsatn.Writer = bsatn.WriterMake(row[:])
    bsatn.WriteString(&writer, name)
    return module.TableInsert(people, bsatn.WriterBytes(&writer))        // "" is success, a text is an error: the call is rolled back
}
```
`odin run tool/build_module -- path/to/package out.wasm` builds it with `web_build.WasmBuild` (`-target:freestanding_wasm32 -no-entry-point`: 30 KB for the example, `module/example/basic`) and checks the result: the exports `__describe_module__`, `__call_reducer__` and `memory` are there and only the namespaces of the ABI are imported, `DatabasePublish` or `spacetime publish --bin-path` publishes it. There is no heap in a module: the buffers are fixed arrays, a call gets an arena in `ctx.allocator`. A table of primitive columns, reducers with parameters, the lifecycle reducers (`.INIT`, `.ON_CONNECT`, `.ON_DISCONNECT`), `TableInsert`, `TableScan`, `TableCount`, `TableClear` and `Log` are there; the session test runs the same steps against the Rust module and the Odin one.

## Tables as Odin types
A table, its column types and the arguments of a reducer can be Odin types, declared once (`module/typed.odin`):
```odin
Team :: enum { Red, Blue }

Unit :: struct {
    id: u64         `st:"key,auto"`,
    team: Team      `st:"index"`,
    path: []Position,
    target: Maybe(Position),
}

Spawn :: struct { team: Team }

units = module.TableAddOf(m, "unit", Unit, public = true)
module.ReducerAddOf(m, "spawn", Spawn, spawn)

spawn :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
    spawn: Spawn
    if !bsatn.ReadValue(args, &spawn) { return "the arguments are wrong" }
    unit: Unit = {team = spawn.team}
    return module.TableInsertOf(units, &unit)       // unit.id is the number the database gave
}
```
The words of the `st` tag: `key`, `auto`, `unique`, `index`, `schedule=<reducer>`; an index over several columns goes into `TableOptions`. `TableUpdateOf` replaces a row, `bsatn.ReadValue` reads one in a scan. Field types: bool, the integers of a fixed size (not `int`), f32, f64, string, the types of bsatn (Identity, Timestamp, ScheduleAt, ...), enums, structs, slices, `Maybe` and unions.

An Odin union is what a Rust module writes as an enum with values. Each variant is a named type; a `struct {}` one carries nothing:
```odin
Blank :: struct {}
Circle :: struct { radius: f32 }
Label :: distinct string
Shape :: union #no_nil { Blank, Circle, Label }
```
`#no_nil` makes the first variant the zero value: a nil union cannot be written.

What the module cannot describe (a tag word that does not exist, a field type that no column can hold, a column number that the table does not have, too many of something) refuses the publish with a text that names it, for example ``table `unit`: field `id` cannot have `kye` in its st tag``.

## What a module in Odin can do
Tables with a primary key, unique columns, an auto increment column and btree indexes; identity, timestamp, option and array columns; enums and structs of the module as column and argument types (`TypeAddEnum`, `TypeAddStruct`); a reducer by name, lifecycle reducers and scheduled reducers; reads and deletes by an index, exact (`TableFind`) or a range (`TableRange`, `TableDeleteRange`), updates by a unique key, deletes by value; views (for everybody or for the caller) and procedures (`module/example/rich`).

## HTTP from a procedure
```odin
response_buffer: [64 * 1024]u8      // the response lives in it

response, error := module.HttpSend({url = "https://example.com/scores", method = .POST, body = body,
    headers = {{"content-type", "application/json"}}, timeout_ms = 5000}, response_buffer[:])
```
`error` is for a request that got no answer; a 404 is an answer (`response.status`). `HttpHeaderValue` reads a header of the response.
Only a procedure can do this, and only with no transaction open: fetch first, then `TransactionBegin` to store. The server refuses private and loopback addresses.

## Ranges of an index
```odin
// levels 3 to 9, and everything above 3
module.TableRange(players, {2}, module.Included(u32(3)), module.Excluded(u32(10)), nil, visit)
module.TableRange(players, {2}, module.Excluded(u32(3)), module.Bound(u32){}, nil, visit)
// an index over game and points: the game is fixed, the range is of the points
module.TableDeleteRange(scores, {1, 2}, module.Bound(u32){}, module.Excluded(u32(20)), prefix = {game})
```
The values have to have the Odin types of the columns (a `u64` for a `u32` column is not the same bytes).

## Views and procedures
Reducers that a schedule or the database itself runs (init, connect, disconnect) cannot be called by clients.

A view can name the column that tells its rows apart, and a client then sees a row that changed as an update, not as one row gone and another one come:
`module.ViewAddOf(m, "leaders", Board, leaders, anonymous = true, key = "id")`. The generator learns it from the version 10 schema (`--server` reads it; with a saved
schema add `--schema-v10`). The column has to be the first of the row and of a fixed size for the generated code to use it.
Adding `key` to a view of a database that is already published breaks its clients, so the server refuses the update: `DatabasePublish(..., break_clients = true)`
(or `HostOptions.break_clients` of a session, or `spacetime publish --break-clients`) allows it and keeps the data. Other modules built before the keys existed update as they are.

```odin
module.ViewAddOf(m, "leaders", Board, leaders, anonymous = true)     // rows of the struct the table `board` was made from
module.ProcedureAddOf(m, "board_total", PointsAbove, BoardTotal, board_total)

leaders :: proc(ctx: ^module.ViewContext) {
    // read tables, and give each row of the view
    module.ViewRowOf(ctx, Board{id = 1, name = "Ada", points = 20})
}

board_total :: proc(ctx: ^module.ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer) {
    if !module.TransactionBegin() { panic("no transaction") }
    total: BoardTotal = {entries = module.TableCount(board)}
    module.TransactionCommit()
    bsatn.WriteValue(result, total)
}
```
A view is subscribed to like a table; one that is not anonymous runs for each caller (`ctx.sender`). A procedure answers with a value and reaches the tables only between `TransactionBegin` and `TransactionCommit`; it cannot answer with an error, a panic makes the call fail. `ViewAdd` and `ProcedureAdd` take a table and columns instead of Odin types.

## Is Rust needed?
No. The server is a release binary that setup downloads, the client is Odin, a module can be Odin (`module/`), and a module is published over HTTP (the CLI is not needed for that). Rust is used for two optional things: the test modules `fixtures/basic-rs` and `fixtures/shapes-rs` (without cargo setup skips them: the session test runs with the Odin module alone, the tests of views, procedures and event tables are skipped) and building the server from source on a platform that has no release. A module can also be written in C#, TypeScript or C++ with their own toolchains: any `.wasm` that follows the module ABI is published the same way.

## Code generation
`odin run tool/generate -- --server 127.0.0.1:3000 --database chat --package game_data --library ../spacetimedb --out game/data.odin` (or `--schema file.json`) writes the row structs with `<Type>Read` / `<Type>Write`, a `Call<Reducer>(&connection, ...)` per reducer, `TablesAdd(&cache)` and `SubscribeAll(&connection, id)`. Then a game does `CacheCollect(&cache, tables.person, PersonRead, people[:])`. A public view is a table of the same kind (`tables.first_team`, read with the reader of its row type). Every primary key, unique column and index of a public table has a `Find<Table>By<Column>(&cache, tables, value)` (more columns: `...By<A>And<B>`): a unique one returns the row and whether it is there, the others fill a slice you give. The lookup by primary key goes straight to the row when the key is the first column; the others read through the table. A procedure has a `Call<Procedure>` as well, and `Read<Procedure>Result(result)` reads the `ProcedureResult` with the same request id.

## A game to try it with
`arena/` is a small multiplayer game whose world lives in a SpacetimeDB database, with a window on raylib and Karl2D; players find each other with p2p (an invite code, or one code through a free relay) and reach the host's database through `tunnel/`. See `arena/README.md`. The p2p host and join part is generic (`session/`: any module, any database name; `Lobby` is the same in one object), so another game gets friends without a server the same way.

## TLS
Give the endpoint `secure = true` (port 443) to reach a database on maincloud or behind a proxy: `ConnectionOpen(&c, {endpoint = {host = "maincloud.spacetimedb.com", port = 443, secure = true}, database = "mygame"}, ...)`. The certificate is checked against the host (p2p `P2P_CA_FILE`, `P2P_TLS_VERIFY` apply).

## The cache
`Cache` keeps the rows of your subscriptions by table (`CacheApply` every message of `ConnectionPoll`), so a game reads rows and not messages: `CacheCollect(&cache, table, PersonRead, people[:])`, `CacheFind` by key, `CacheEvents` for what changed this frame (INSERT, UPDATE with the old row, DELETE). All storage is yours (slots, buckets, bytes, events); a full cache sets `failed` instead of growing.

## Design
- **No threads, no callbacks from other threads.** The socket is non blocking and `ConnectionPoll` is called when the program wants (a game frame, a Godot `_process`, a loop of a tool). Nothing in it runs when
  it is not called, so it fits an engine that owns its threads.
- **No hidden allocations.** The buffers of the socket, the send buffer and the writers are the caller's (or fixed arrays of the struct); decoding a message takes an allocator for its arrays (an arena that is
  cleared after each message), strings and byte slices point into the received frame. `-define` and the sizes of the buffers are the application's decision.
- **The protocol is the server's own.** `bsatn.odin` and `protocol.odin` are written from `spacetimedb/SpacetimeDB/crates/client-api-messages/src/websocket/v2.rs` and the BSATN document of its docs, and
  tested against a real server of the release the library names (`SPACETIMEDB_VERSION` in setup.odin). Frames are not compressed unless you give `ConnectionConfig.inflate` memory (then `compression=Gzip` is asked for and big frames are inflated into it, `ServerFrameInflate`); Brotli is not read (not in the Odin core).
- **A server is a process.** The CLI makes the keys and starts the standalone server as a child; the library stops the whole tree. Everything the server writes lives in the folder you give.
- **The sources are the manual.** Setup clones SpacetimeDB into the library (server, protocol, module ABI, the C#, Rust and TypeScript SDKs, docs) and, into references/, BitCraftPublic (the server of a real MMO), the Python SDK, the C++ module
  bindings, the cookbook of clockworklabs and spacetime-studio of ElegonCode (a desktop manager that uses the REST side). They are the first place to look for how something is meant to work.

## Limits
- `ws://` and `http://` only (a database behind TLS needs a proxy for now); no reconnect; websocket protocols v2 and v3; no Brotli or Gzip frames; the JSON helper reads strings only.
- Modules in Odin: a view takes no parameters and gives at most 128 KB of rows, a reducer has no return value, a view has at most one key column (TODO.md).
- On Windows the output of the server is thrown away unless `show_output` is set (a child does not inherit a file handle made by `os.create`); the log of what a module writes is `DatabaseLogs`.
- The CLI, when run, writes a `cli.toml` to the user's SpacetimeDB folder the first time; the server of the library keeps its own files in the `root` you pass.
