#+build !js
package spacetimedb

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"

// A session with the module `fixtures/shapes-rs`: a view, an event table and a scheduled reducer, seen from a client that keeps a cache.

@(private = "file")
Seen :: struct {
    table: int,
    text: string,
}

// Has the event table told this text since the events were last cleared?
@(private = "file")
toldText :: proc(pump: ^Pump, user: rawptr) -> bool {
    seen: ^Seen = cast(^Seen)user
    for event in CacheEvents(pump.cache) {
        if event.table != seen.table || event.kind != .INSERT { continue }
        reader: Reader = ReaderMake(event.row)
        if ReadString(&reader) == seen.text { return true }
    }
    return false
}

@(private = "file")
setScore :: proc(t: ^testing.T, pump: ^Pump, name: string, points: u32, team: u32) {
    buffer: [128]u8
    args: Writer = WriterMake(buffer[:])
    WriteString(&args, name)
    WriteU32(&args, points)
    WriteU32(&args, team)
    CacheClearEvents(pump.cache)
    outcome, text := callReducer(pump, "set_score", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "set_score: %v %s", outcome, text)
}

// How many events of a kind a table has had since they were cleared
@(private = "file")
eventCount :: proc(cache: ^Cache, table: int, kind: CacheEventKind) -> (count: int) {
    for event in CacheEvents(cache) { if event.table == table && event.kind == kind { count += 1 } }
    return
}

@(test)
test_a_view_an_event_table_and_a_scheduled_reducer_reach_the_cache :: proc(t: ^testing.T) {
    module_path: string = FixturePath("shapes-rs")
    if module_path == "" || !os.exists(ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module (it needs Rust): odin run spacetimedb/tool/setup")
        return
    }
    module, read_error := os.read_entire_file(module_path, context.temp_allocator)
    testing.expect(t, read_error == nil)
    root: string = "spacetimedb_test_server_shapes"
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = PORT_FREE, in_memory = true}), "the server starts")
    defer ServerStop(&server)

    response: [8192]u8
    _, token_view, made := IdentityCreate(server.endpoint, response[:])
    testing.expect(t, made)
    token: string = fmt.tprintf("%s", token_view)
    published: HttpResult = DatabasePublish(server.endpoint, "shapes", module, token, response[:])
    testing.expectf(t, published.ok && published.status == 200, "the module is published: %d %s", published.status, string(published.body))

    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    receive, message_buffer: [1 << 16]u8
    connection: Connection
    testing.expect(t, ConnectionOpen(&connection, {endpoint = server.endpoint, database = "shapes", token = token}, receive[:], message_buffer[:]))
    defer ConnectionClose(&connection)

    slots: [64]CacheSlot
    buckets: [64]i32
    bytes: [8192]u8
    events: [32]CacheEvent
    tables: [4]CacheTable
    cache: Cache
    CacheInit(&cache, {slots = slots[:], buckets = buckets[:], bytes = bytes[:], events = events[:], tables = tables[:]})
    score: int = CacheTableAdd(&cache, "score", 8)
    first_team: int = CacheTableAdd(&cache, "first_team")      // a view has no key of its own: a change arrives as a delete and an insert
    shout: int = CacheTableAdd(&cache, "shout")
    pump: Pump = {&connection, &cache, allocator}

    _, greeted := ConnectionWait(&connection, isInitial, nil, allocator)
    testing.expect(t, greeted)
    queries: [3]string = {"SELECT * FROM score", "SELECT * FROM first_team", "SELECT * FROM shout"}
    ConnectionSubscribe(&connection, 1, queries[:])
    applied, got_applied := ConnectionWait(&connection, isApplied, nil, allocator)
    testing.expect(t, got_applied, "the view and the event table can be subscribed to")
    CacheApply(&cache, applied)

    // the view holds the rows of team 1 only
    setScore(t, &pump, "Ada", 10, 1)
    setScore(t, &pump, "Bob", 5, 2)
    testing.expect_value(t, CacheCount(&cache, score), 2)
    testing.expect_value(t, CacheCount(&cache, first_team), 1)

    // a change of a row that the view shows
    setScore(t, &pump, "Ada", 20, 1)
    testing.expect_value(t, eventCount(&cache, score, .UPDATE), 1)
    testing.expect_value(t, eventCount(&cache, first_team, .DELETE), 1)
    testing.expect_value(t, eventCount(&cache, first_team, .INSERT), 1)
    it: CacheIterator = {table = first_team}
    row, has_row := CacheNext(&cache, &it)
    testing.expect(t, has_row)
    reader: Reader = ReaderMake(row)
    _ = ReadU64(&reader)
    testing.expect_value(t, ReadString(&reader), "Ada")
    testing.expect_value(t, ReadU32(&reader), 20)
    testing.expect_value(t, ReadU32(&reader), 1)

    // a row that leaves the view stays in the table
    setScore(t, &pump, "Ada", 20, 2)
    testing.expect_value(t, CacheCount(&cache, first_team), 0)
    testing.expect_value(t, CacheCount(&cache, score), 2)

    // an event table tells its rows and keeps none
    buffer: [128]u8
    args: Writer = WriterMake(buffer[:])
    WriteString(&args, "now")
    CacheClearEvents(&cache)
    outcome, text := callReducer(&pump, "say", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "say: %v %s", outcome, text)
    seen: Seen = {shout, "now"}
    testing.expect(t, pumpUntil(&pump, toldText, &seen), "the event row came")
    testing.expect_value(t, CacheCount(&cache, shout), 0)

    // the scheduled reducer runs later and says the text through the same table
    WriterReset(&args)
    WriteU64(&args, 100)
    WriteString(&args, "later")
    CacheClearEvents(&cache)
    sent: time.Tick = time.tick_now()
    outcome, text = callReducer(&pump, "say_later", WriterBytes(&args))
    testing.expectf(t, outcome == .OK, "say_later: %v %s", outcome, text)
    seen = {shout, "later"}
    testing.expect(t, pumpUntil(&pump, toldText, &seen), "the scheduled reducer ran")
    testing.expect(t, time.tick_since(sent) >= 80 * time.Millisecond, "not before its time")
}
