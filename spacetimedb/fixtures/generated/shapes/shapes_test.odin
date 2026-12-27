package shapes

// Written by hand, next to the generated file: the generated views, lookups and procedure calls against a server that runs `fixtures/shapes-rs`

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import st "../../.."

// Polls (and feeds the cache) until the answer to a request comes
waitFor :: proc(connection: ^st.Connection, cache: ^st.Cache, request: u32, allocator: runtime.Allocator) -> (answer: st.ServerMessage, ok: bool) {
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < st.Scaled(5 * time.Second) {
        message, got := st.ConnectionPoll(connection, allocator)
        if !got {
            time.sleep(2 * time.Millisecond)
            continue
        }
        st.CacheApply(cache, message)
        #partial switch m in message {
        case st.ReducerResult: if m.request_id == request { return message, m.outcome == .OK }
        case st.ProcedureResult: if m.request_id == request { return message, m.returned }
        }
    }
    return nil, false
}

isGreeting :: proc(message: st.ServerMessage, user: rawptr) -> bool {
    _, is_greeting := message.(st.InitialConnection)
    return is_greeting
}

isApplied :: proc(message: st.ServerMessage, user: rawptr) -> bool {
    _, applied := message.(st.SubscribeApplied)
    return applied
}

@(test)
test_generated_views_and_procedures_work_against_a_server :: proc(t: ^testing.T) {
    module_path: string = st.FixturePath("shapes-rs")
    if module_path == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module (it needs Rust): odin run spacetimedb/tool/setup")
        return
    }
    module, read_error := os.read_entire_file(module_path, context.temp_allocator)
    testing.expect(t, read_error == nil)
    root: string = "spacetimedb_test_server_generated_shapes"
    defer st.ServerRemove(root)
    server: st.Server
    testing.expect(t, st.ServerStart(&server, {root = root, port = st.PORT_FREE, in_memory = true}), "the server starts")
    defer st.ServerStop(&server)

    response: [8192]u8
    _, token_view, made := st.IdentityCreate(server.endpoint, response[:])
    testing.expect(t, made)
    token: string = fmt.tprintf("%s", token_view)
    published: st.HttpResult = st.DatabasePublish(server.endpoint, "shapes", module, token, response[:])
    testing.expectf(t, published.ok && published.status == 200, "the module is published: %d %s", published.status, string(published.body))

    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    receive, message_buffer: [1 << 16]u8
    connection: st.Connection
    testing.expect(t, st.ConnectionOpen(&connection, {endpoint = server.endpoint, database = "shapes", token = token}, receive[:], message_buffer[:]))
    defer st.ConnectionClose(&connection)

    slots: [64]st.CacheSlot
    buckets: [64]i32
    bytes: [8192]u8
    events: [32]st.CacheEvent
    tables: [4]st.CacheTable
    cache: st.Cache
    st.CacheInit(&cache, {slots = slots[:], buckets = buckets[:], bytes = bytes[:], events = events[:], tables = tables[:]})
    kept: Tables = TablesAdd(&cache)

    _, greeted := st.ConnectionWait(&connection, isGreeting, nil, allocator)
    testing.expect(t, greeted)
    SubscribeAll(&connection, 1)
    applied, got_applied := st.ConnectionWait(&connection, isApplied, nil, allocator)
    testing.expect(t, got_applied, "every table and view can be subscribed to")
    st.CacheApply(&cache, applied)

    for request in ([]u32{CallSetScore(&connection, "Ada", 10, 1), CallSetScore(&connection, "Bob", 5, 2), CallSetScore(&connection, "Cy", 7, 1)}) {
        _, done := waitFor(&connection, &cache, request, allocator)
        testing.expect(t, done, "set_score")
    }

    // the views, read like any table
    rows: [4]Score
    testing.expect_value(t, len(st.CacheCollect(&cache, kept.first_team, ScoreRead, rows[:])), 2)
    second: []Score = st.CacheCollect(&cache, kept.second_team_first, ScoreRead, rows[:])
    testing.expect_value(t, len(second), 1)
    if len(second) == 1 { testing.expect_value(t, second[0].name, "Bob") }

    // the lookups of the primary key, the unique column and the index
    ada, by_name := FindScoreByName(&cache, kept, "Ada")
    testing.expect(t, by_name)
    testing.expect_value(t, ada.points, 10)
    again, by_id := FindScoreById(&cache, kept, ada.id)
    testing.expect(t, by_id)
    testing.expect_value(t, again.name, "Ada")
    testing.expect_value(t, len(FindScoreByTeam(&cache, kept, 1, rows[:])), 2)
    testing.expect_value(t, len(FindScoreByTeam(&cache, kept, 3, rows[:])), 0)

    // a procedure that answers with a value
    answer, answered := waitFor(&connection, &cache, CallTeamTotal(&connection, 1), allocator)
    testing.expect(t, answered, "team_total")
    if answered {
        total, ok := ReadTeamTotalResult(answer.(st.ProcedureResult))
        testing.expect(t, ok)
        testing.expect_value(t, total.players, 2)
        testing.expect_value(t, total.points, 17)
    }

    // one that answers with nothing
    _, pinged := waitFor(&connection, &cache, CallPing(&connection), allocator)
    testing.expect(t, pinged, "ping")
}
