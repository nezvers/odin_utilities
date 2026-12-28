#+build !js
package spacetimedb

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import pcap "../process_capture"

// A session with the module `module/example/rich`: what a module in Odin can do besides primitive columns, seen from a client that keeps a cache.

@(private)
Pump :: struct {
    connection: ^Connection,
    cache: ^Cache,
    allocator: runtime.Allocator,
}

// Polls (and feeds the cache) until `done` says so or the time is out. True when it was done.
@(private)
pumpUntil :: proc(pump: ^Pump, done: proc(pump: ^Pump, user: rawptr) -> bool, user: rawptr, timeout: time.Duration = 5 * time.Second) -> bool {
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < timeout {
        message, got := ConnectionPoll(pump.connection, pump.allocator)
        if got {
            CacheApply(pump.cache, message)
            continue
        }
        if done(pump, user) { return true }
        time.sleep(2 * time.Millisecond)
    }
    return done(pump, user)
}

// Calls a reducer and waits for its result; every message that comes meanwhile goes to the cache
@(private)
callReducer :: proc(pump: ^Pump, name: string, arguments: []u8) -> (outcome: ReducerOutcomeKind, text: string) {
    request: u32 = ConnectionCallReducer(pump.connection, name, arguments)
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < 5 * time.Second {
        message, got := ConnectionPoll(pump.connection, pump.allocator)
        if !got {
            time.sleep(2 * time.Millisecond)
            continue
        }
        CacheApply(pump.cache, message)
        if result, is_result := message.(ReducerResult); is_result && result.request_id == request {
            if result.outcome == .ERROR {
                reader: Reader = ReaderMake(result.value)
                return result.outcome, fmt.tprintf("%s", ReadString(&reader))
            }
            return result.outcome, fmt.tprintf("%s", result.message)
        }
    }
    return .INTERNAL_ERROR, "no answer"
}

// Calls a procedure and waits for its answer; every message that comes meanwhile goes to the cache
@(private = "file")
callProcedure :: proc(pump: ^Pump, name: string, arguments: []u8) -> (answer: ProcedureResult, returned: bool) {
    request: u32 = ConnectionCallProcedure(pump.connection, name, arguments)
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < 5 * time.Second {
        message, got := ConnectionPoll(pump.connection, pump.allocator)
        if !got {
            time.sleep(2 * time.Millisecond)
            continue
        }
        CacheApply(pump.cache, message)
        if result, is_result := message.(ProcedureResult); is_result && result.request_id == request { return result, result.returned }
    }
    return {message = "no answer"}, false
}

@(private = "file")
countAtLeast :: proc(pump: ^Pump, user: rawptr) -> bool {
    return CacheCount(pump.cache, (cast(^int)user)^) >= 2
}

@(test)
test_a_module_in_odin_with_keys_indexes_and_a_schedule :: proc(t: ^testing.T) {
    module_path: string = FixturePath("rich-odin")
    if module_path == "" || !os.exists(ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    module, read_error := os.read_entire_file(module_path, context.temp_allocator)
    testing.expect(t, read_error == nil)
    root: string = "spacetimedb_test_server_rich"
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = PORT_FREE, in_memory = true}), "the server starts")
    defer ServerStop(&server)

    response: [8192]u8
    _, token_view, made := IdentityCreate(server.endpoint, response[:])
    testing.expect(t, made)
    token: string = fmt.tprintf("%s", token_view)
    published: HttpResult = DatabasePublish(server.endpoint, "rich", module, token, response[:])
    testing.expectf(t, published.ok && published.status == 200, "the module is published: %d %s", published.status, string(published.body))

    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    receive, message_buffer: [1 << 16]u8
    connection: Connection
    testing.expect(t, ConnectionOpen(&connection, {endpoint = server.endpoint, database = "rich", token = token}, receive[:], message_buffer[:]))
    defer ConnectionClose(&connection)

    slots: [64]CacheSlot
    buckets: [64]i32
    bytes: [8192]u8
    events: [32]CacheEvent
    tables: [7]CacheTable
    cache: Cache
    CacheInit(&cache, {slots = slots[:], buckets = buckets[:], bytes = bytes[:], events = events[:], tables = tables[:]})
    player: int = CacheTableAdd(&cache, "player", 8)
    board: int = CacheTableAdd(&cache, "board", 8)
    tick_log: int = CacheTableAdd(&cache, "tick_log", 8)
    unit: int = CacheTableAdd(&cache, "unit", 8)
    leaders: int = CacheTableAdd(&cache, "leaders", 8)        // the module names `id` as the key of both views
    mine: int = CacheTableAdd(&cache, "my_players", 8)
    drawing: int = CacheTableAdd(&cache, "drawing", 8)
    pump: Pump = {&connection, &cache, allocator}

    _, greeted := ConnectionWait(&connection, isInitial, nil, allocator)
    testing.expect(t, greeted)
    queries: [7]string = {"SELECT * FROM drawing", "SELECT * FROM player", "SELECT * FROM board", "SELECT * FROM tick_log", "SELECT * FROM unit", "SELECT * FROM leaders", "SELECT * FROM my_players"}
    ConnectionSubscribe(&connection, 1, queries[:])
    applied, got_applied := ConnectionWait(&connection, isApplied, nil, allocator)
    testing.expect(t, got_applied)
    CacheApply(&cache, applied)

    // a player with an automatic id, an identity, an option and an array
    buffer: [256]u8
    args: Writer = WriterMake(buffer[:])
    WriteString(&args, "Ada")
    WriteU32(&args, 3)
    WriteLength(&args, 2)
    WriteString(&args, "a")
    WriteString(&args, "bc")
    outcome, text := callReducer(&pump, "create_player", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "create_player: %v %s", outcome, text)
    testing.expect_value(t, CacheCount(&cache, player), 1)
    it: CacheIterator = {table = player}
    row, has_row := CacheNext(&cache, &it)
    testing.expect(t, has_row)
    reader: Reader = ReaderMake(row)
    testing.expect_value(t, ReadU64(&reader), 1)                       // the number that the database gave
    testing.expect_value(t, ReadString(&reader), "Ada")
    testing.expect_value(t, ReadU32(&reader), 3)
    identity: Identity = ReadIdentity(&reader)
    testing.expect(t, identity == connection.identity, "the owner is the caller")
    testing.expect_value(t, ReadTag(&reader), 1)                       // score: none
    testing.expect_value(t, ReadLength(&reader), 2)
    testing.expect_value(t, ReadString(&reader), "a")
    testing.expect_value(t, ReadString(&reader), "bc")
    testing.expect(t, ReadI64(&reader) > 0 && !ReaderFailed(&reader), "the timestamp of the call")

    testing.expect_value(t, CacheCount(&cache, mine), 1)             // the view of the caller

    // the name is unique: the second one is refused and nothing changes
    WriterReset(&args)
    WriteString(&args, "Ada")
    WriteU32(&args, 9)
    WriteLength(&args, 0)
    outcome, text = callReducer(&pump, "create_player", WriterBytes(&args))
    testing.expect_value(t, outcome, ReducerOutcomeKind.ERROR)
    testing.expect_value(t, CacheCount(&cache, player), 1)

    // an update by the primary key: the first call inserts, the second replaces the row (one UPDATE event)
    for points in ([2]u32{10, 20}) {
        WriterReset(&args)
        WriteU64(&args, 7)
        WriteString(&args, "Ada")
        WriteU32(&args, points)
        CacheClearEvents(&cache)
        outcome, text = callReducer(&pump, "set_points", WriterBytes(&args))
        testing.expectf(t, outcome == .OK, "set_points: %v %s", outcome, text)
    }
    testing.expect_value(t, CacheCount(&cache, board), 1)
    updates, others: int                                             // of the board alone: the view of the leaders has events too
    for event in CacheEvents(&cache) {
        if event.table != board { continue }
        if event.kind == .UPDATE { updates += 1 } else { others += 1 }
    }
    testing.expect(t, updates == 1 && others == 0, "the second call is an update of the same key")

    // a view with a key: a row of it that changes is an update too
    for points in ([2]u32{25, 20}) {
        WriterReset(&args)
        WriteU64(&args, 7)
        WriteString(&args, "Ada")
        WriteU32(&args, points)
        CacheClearEvents(&cache)
        outcome, text = callReducer(&pump, "set_points", WriterBytes(&args))
        testing.expectf(t, outcome == .OK, "set_points: %v %s", outcome, text)
        updates, others = 0, 0
        for event in CacheEvents(&cache) {
            if event.table != leaders { continue }
            if event.kind == .UPDATE { updates += 1 } else { others += 1 }
        }
        testing.expectf(t, updates == 1 && others == 0, "the changed row of the view: %d updates, %d others", updates, others)
    }

    // the anonymous view holds the board entries with 20 points or more, and the procedure counts them
    testing.expect_value(t, CacheCount(&cache, leaders), 1)
    for wanted in ([2][3]u64{{20, 1, 20}, {21, 0, 0}}) {
        WriterReset(&args)
        WriteU32(&args, u32(wanted[0]))
        answer, answered := callProcedure(&pump, "board_total", WriterBytes(&args))
        testing.expectf(t, answered, "board_total: %s", answer.message)
        total: Reader = ReaderMake(answer.value)
        testing.expect_value(t, ReadU64(&total), wanted[1])
        testing.expect_value(t, ReadU64(&total), wanted[2])
        testing.expect(t, !ReaderFailed(&total) && ReaderLeft(&total) == 0)
    }
    nothing_answer, nothing_answered := callProcedure(&pump, "nothing", nil)
    testing.expectf(t, nothing_answered && len(nothing_answer.value) == 0, "nothing: %s", nothing_answer.message)
    // arguments that are too short make the procedure panic: the call fails
    _, short_answered := callProcedure(&pump, "board_total", {})
    testing.expect(t, !short_answered)

    // ranges of an index. Ada has level 3: above 2, not above 3 (an excluded end)
    for wanted in ([2][2]u32{{2, 1}, {3, 0}}) {
        WriterReset(&args)
        WriteU32(&args, wanted[0])
        answer, answered := callProcedure(&pump, "players_above", WriterBytes(&args))
        testing.expectf(t, answered, "players_above: %s", answer.message)
        counted: Reader = ReaderMake(answer.value)
        testing.expect_value(t, ReadU32(&counted), wanted[1])
    }
    // two columns: the game is fixed, the points are a range with the low end in and the high end out
    Added :: struct { game: string, points: u32 }
    for added in ([]Added{{"a", 10}, {"a", 20}, {"a", 30}, {"b", 20}}) {
        WriterReset(&args)
        WriteU64(&args, 0)
        WriteString(&args, added.game)
        WriteU32(&args, added.points)
        outcome, text = callReducer(&pump, "add_score", WriterBytes(&args))
        testing.expectf(t, outcome == .OK, "add_score: %v %s", outcome, text)
    }
    Asked :: struct { game: string, low, high, rows: u32 }
    counts :: proc(t: ^testing.T, pump: ^Pump, asked: []Asked) {
        for one in asked {
            buffer: [64]u8
            args: Writer = WriterMake(buffer[:])
            WriteString(&args, one.game)
            WriteU32(&args, one.low)
            WriteU32(&args, one.high)
            answer, answered := callProcedure(pump, "count_scores", WriterBytes(&args))
            testing.expectf(t, answered, "count_scores: %s", answer.message)
            counted: Reader = ReaderMake(answer.value)
            testing.expectf(t, ReadU32(&counted) == one.rows, "scores of %s from %d to below %d: %d rows", one.game, one.low, one.high, one.rows)
        }
    }
    counts(t, &pump, {{"a", 10, 30, 2}, {"a", 0, 100, 3}, {"a", 11, 20, 0}, {"b", 0, 100, 1}, {"c", 0, 100, 0}})
    WriterReset(&args)
    WriteString(&args, "a")
    WriteU32(&args, 0)
    WriteU32(&args, 20)
    outcome, text = callReducer(&pump, "trim_scores", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "trim_scores: %v %s", outcome, text)
    counts(t, &pump, {{"a", 0, 100, 2}, {"b", 0, 100, 1}})
    outcome, _ = callReducer(&pump, "trim_scores", WriterBytes(&args))
    testing.expect_value(t, outcome, ReducerOutcomeKind.ERROR)          // nothing left there

    // a union column: each variant goes in as arguments and comes back in a row
    drawn: []u8
    {
        shapes: Writer = WriterMake(make([]u8, 128, context.temp_allocator))
        WriteTag(&shapes, 0)                                 // Blank
        first: int = shapes.length
        WriteTag(&shapes, 1)                                 // Circle
        WriteF32(&shapes, 2.5)
        second: int = shapes.length
        WriteTag(&shapes, 2)                                 // Label
        WriteString(&shapes, "hi")
        drawn = WriterBytes(&shapes)
        for part in ([][]u8{drawn[:first], drawn[first:second], drawn[second:]}) {
            WriterReset(&args)
            WriteU64(&args, 0)
            WriteRaw(&args, part)
            outcome, text = callReducer(&pump, "draw", WriterBytes(&args))
            testing.expectf(t, outcome == .OK, "draw: %v %s", outcome, text)
        }
    }
    testing.expect_value(t, CacheCount(&cache, drawing), 3)
    seen_shapes: int
    drawing_it: CacheIterator = {table = drawing}
    for stored in CacheNext(&cache, &drawing_it) {
        shape: Reader = ReaderMake(stored)
        _ = ReadU64(&shape)
        switch ReadTag(&shape) {
        case 0: seen_shapes |= 1
        case 1: if ReadF32(&shape) == 2.5 { seen_shapes |= 2 }
        case 2: if ReadString(&shape) == "hi" { seen_shapes |= 4 }
        }
        testing.expect(t, !ReaderFailed(&shape) && ReaderLeft(&shape) == 0)
    }
    testing.expect_value(t, seen_shapes, 7)
    // the module sees which variant came
    WriterReset(&args)
    WriteU64(&args, 0)
    WriteTag(&args, 1)
    WriteF32(&args, 0)
    outcome, text = callReducer(&pump, "draw", WriterBytes(&args))
    testing.expect_value(t, text, "a circle needs a radius")

    // HTTP from a procedure. The server refuses its own machine, which shows that it read the request and the module the error
    fetched :: proc(t: ^testing.T, pump: ^Pump, url: string) -> (status, length: u32, dated: bool, error: string) {
        args: Writer = WriterMake(make([]u8, 256, context.temp_allocator))
        WriteString(&args, url)
        answer, answered := callProcedure(pump, "fetch", WriterBytes(&args))
        testing.expectf(t, answered, "fetch: %s", answer.message)
        value: Reader = ReaderMake(answer.value)
        status, length = ReadU32(&value), ReadU32(&value)
        dated = ReadBool(&value)
        return status, length, dated, strings.clone(ReadString(&value), context.temp_allocator)
    }
    refused_status, _, _, refusal := fetched(t, &pump, fmt.tprintf("http://127.0.0.1:%d/v1/ping", server.endpoint.port))
    testing.expectf(t, refused_status == 0 && strings.contains(refusal, "private"), "a request to the server's own machine: %d %s", refused_status, refusal)
    if os.get_env("SPACETIMEDB_LIVE", context.temp_allocator) == "1" {
        status, _, dated, problem := fetched(t, &pump, "https://maincloud.spacetimedb.com/v1/ping")
        testing.expectf(t, status == 200 && dated && problem == "", "a request to the public cloud: %d %v %s", status, dated, problem)
    } else {
        fmt.println("SKIPPED: an HTTP request of a procedure that gets an answer, set SPACETIMEDB_LIVE=1")
    }

    // a delete by the unique index
    WriterReset(&args)
    WriteString(&args, "Ada")
    outcome, text = callReducer(&pump, "remove_player", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "remove_player: %v %s", outcome, text)
    testing.expect_value(t, CacheCount(&cache, player), 0)
    testing.expect_value(t, CacheCount(&cache, mine), 0)
    outcome, text = callReducer(&pump, "remove_player", WriterBytes(&args))
    testing.expect_value(t, outcome, ReducerOutcomeKind.ERROR)
    testing.expect_value(t, text, "no such player")

    // columns of an enum and a struct of the module: the arguments, the row, and a delete by the index of the enum
    for team in ([3]u8{0, 1, 1}) {
        WriterReset(&args)
        WriteTag(&args, team)
        WriteF32(&args, 2)
        WriteF32(&args, 3)
        outcome, text = callReducer(&pump, "spawn_unit", WriterBytes(&args))
        testing.expectf(t, outcome == .OK, "spawn_unit: %v %s", outcome, text)
    }
    testing.expect_value(t, CacheCount(&cache, unit), 3)
    unit_it: CacheIterator = {table = unit}
    unit_row, has_unit := CacheNext(&cache, &unit_it)
    testing.expect(t, has_unit)
    reader = ReaderMake(unit_row)
    _ = ReadU64(&reader)
    _ = ReadTag(&reader)                                               // the team
    testing.expect_value(t, ReadF32(&reader), 2)
    testing.expect_value(t, ReadF32(&reader), 3)
    testing.expect_value(t, ReadLength(&reader), 1)
    _, _ = ReadF32(&reader), ReadF32(&reader)
    testing.expect_value(t, ReadTag(&reader), 1)                       // target: none
    testing.expect(t, !ReaderFailed(&reader) && ReaderLeft(&reader) == 0, "the row is what the types say")
    WriterReset(&args)
    WriteTag(&args, 1)
    outcome, text = callReducer(&pump, "remove_team", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "remove_team: %v %s", outcome, text)
    testing.expect_value(t, CacheCount(&cache, unit), 1)

    // the schema names the types, so generated code has them
    schema_response: []u8 = make([]u8, 1 << 16, context.temp_allocator)
    schema: HttpResult = DatabaseSchema(server.endpoint, "rich", token, schema_response)
    testing.expect(t, schema.ok && schema.status == 200)
    keys_response: []u8 = make([]u8, 1 << 16, context.temp_allocator)
    keys: HttpResult = DatabaseSchema(server.endpoint, "rich", token, keys_response, 10)
    testing.expect(t, keys.ok && keys.status == 200)
    source, generated := GenerateSource(string(schema.body), {library = "../spacetimedb", schema_v10 = string(keys.body)}, context.temp_allocator)
    testing.expect(t, generated)
    for wanted in ([]string{"Team :: enum u8", "Position :: struct", "path: []Position", "target: Maybe(Position)", "FindUnitByTeam ::", "Shape :: union", "Shape_Blank :: struct {}", "Shape_Circle :: struct { value: Circle }", "Shape_Label :: struct { value: string }", "leaders: int", "my_players: int", "st.CacheTableAdd(cache, \"leaders\", 8)", "st.CacheTableAdd(cache, \"my_players\", 8)", "ReadBoardTotalResult :: proc(result: st.ProcedureResult) -> (value: BoardTotal, ok: bool)", "CallNothing ::", "FindBoardByName :: proc(cache: ^st.Cache, tables: Tables, name: string) -> (row: Board, found: bool)", "CallSpawnUnit :: proc(connection: ^st.Connection, team: Team, at: Position)"}) {
        testing.expectf(t, strings.contains(source, wanted), "the generated code has %s", wanted)
    }
    // and it compiles, with everything this module has
    FOLDER :: "spacetimedb_test_generated_rich"
    os.make_directory(FOLDER)
    defer {
        os.remove(FOLDER + "/rich.odin")
        os.remove(FOLDER)
    }
    testing.expect(t, os.write_entire_file(FOLDER + "/rich.odin", source) == nil)
    check, _, check_errors, check_error := pcap.Exec({command = {"odin", "check", FOLDER, "-no-entry-point", "-strict-style", "-vet"}}, context.temp_allocator)
    testing.expectf(t, check_error == nil && check.exit_code == 0, "the generated code of the rich module compiles: %s", string(check_errors))

    // a scheduled reducer: it runs on its own, every 50 ms, until the schedule is cleared
    WriterReset(&args)
    WriteU64(&args, 50)
    outcome, text = callReducer(&pump, "start_ticks", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "start_ticks: %v %s", outcome, text)
    ticks: int = tick_log
    testing.expect(t, pumpUntil(&pump, countAtLeast, &ticks), "the scheduled reducer ran at least twice")
    callReducer(&pump, "stop_ticks", nil)
}
