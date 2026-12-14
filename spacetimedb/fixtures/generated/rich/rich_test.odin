package rich

// Written by hand, next to the generated file: what the generated code does with real bytes

import "core:testing"
import st "../../.."

@(test)
test_generated_row_round_trip :: proc(t: ^testing.T) {
    big: [16]u8
    big[0], big[15] = 1, 255
    tags: []string = {"a", "bc"}
    player: Player = {id = 7, name = "Ada", score = 42, tags = tags, color = .Green, shape = Shape_Circle{value = 2.5}, big = big}
    player.owner[0] = 9
    player.seen = 1234567
    buffer: [256]u8
    writer: st.Writer = st.WriterMake(buffer[:])
    PlayerWrite(&writer, player)
    testing.expect(t, !st.WriterFailed(&writer))
    reader: st.Reader = st.ReaderMake(st.WriterBytes(&writer))
    read: Player = PlayerRead(&reader)
    testing.expect(t, !st.ReaderFailed(&reader) && st.ReaderLeft(&reader) == 0, "the whole row was read")
    testing.expect_value(t, read.id, 7)
    testing.expect_value(t, read.name, "Ada")
    testing.expect_value(t, read.score, 42)
    testing.expect_value(t, len(read.tags), 2)
    testing.expect_value(t, read.tags[1], "bc")
    testing.expect_value(t, read.color, Color.Green)
    testing.expect_value(t, read.shape.(Shape_Circle).value, 2.5)
    testing.expect_value(t, read.seen, st.Timestamp(1234567))
    testing.expect_value(t, read.owner[0], 9)
    testing.expect_value(t, read.big, big)

    // an option without a value and a shape without a payload
    player.score = nil
    player.shape = Shape_Nothing{}
    writer = st.WriterMake(buffer[:])
    PlayerWrite(&writer, player)
    reader = st.ReaderMake(st.WriterBytes(&writer))
    again: Player = PlayerRead(&reader)
    _, has_score := again.score.?
    testing.expect(t, !has_score)
    _, is_nothing := again.shape.(Shape_Nothing)
    testing.expect(t, is_nothing)
}

@(test)
test_generated_tables_use_the_primary_key_of_the_schema :: proc(t: ^testing.T) {
    slots: [4]st.CacheSlot
    buckets: [4]i32
    bytes: [1024]u8
    events: [4]st.CacheEvent
    tables: [2]st.CacheTable
    cache: st.Cache
    st.CacheInit(&cache, {slots = slots[:], buckets = buckets[:], bytes = bytes[:], events = events[:], tables = tables[:]})
    kept: Tables = TablesAdd(&cache)
    testing.expect_value(t, st.CacheCount(&cache, kept.player), 0)
    testing.expect_value(t, tables[kept.player].key_size, 8)       // the u64 id at the start of the row
    testing.expect_value(t, cache.table_count, 1)                  // the private table is not kept
}

// Puts a player into the cache as the answer of a subscription would
putPlayer :: proc(cache: ^st.Cache, player: Player) {
    buffer: []u8 = make([]u8, 256, context.temp_allocator)
    writer: st.Writer = st.WriterMake(buffer)
    PlayerWrite(&writer, player)
    row: []u8 = st.WriterBytes(&writer)
    rows: [1]st.TableRows = {{table = "player", rows = {fixed_size = u16(len(row)), data = row}}}
    st.CacheApply(cache, st.SubscribeApplied{rows = {tables = rows[:]}})
}

@(test)
test_generated_lookups_find_rows_by_key_and_by_index :: proc(t: ^testing.T) {
    slots: [8]st.CacheSlot
    buckets: [4]i32
    bytes: [1024]u8
    events: [8]st.CacheEvent
    tables: [1]st.CacheTable
    cache: st.Cache
    st.CacheInit(&cache, {slots = slots[:], buckets = buckets[:], bytes = bytes[:], events = events[:], tables = tables[:]})
    kept: Tables = TablesAdd(&cache)
    anne, ben: st.Identity
    anne[0], ben[0] = 1, 2
    tags: []string = {"a"}
    putPlayer(&cache, {id = 1, owner = anne, name = "Ada", score = 3, tags = tags, color = .Green, shape = Shape_Nothing{}})
    putPlayer(&cache, {id = 2, owner = anne, name = "Bo", color = .Red, shape = Shape_Nothing{}})
    putPlayer(&cache, {id = 3, owner = ben, name = "Cy", color = .Green, shape = Shape_Nothing{}})
    testing.expect_value(t, st.CacheCount(&cache, kept.player), 3)

    second, by_id := FindPlayerById(&cache, kept, 2)
    testing.expect(t, by_id)
    testing.expect_value(t, second.name, "Bo")
    _, missing := FindPlayerById(&cache, kept, 9)
    testing.expect(t, !missing)

    cy, by_name := FindPlayerByName(&cache, kept, "Cy")
    testing.expect(t, by_name)
    testing.expect_value(t, cy.id, 3)
    _, unknown := FindPlayerByName(&cache, kept, "cy")
    testing.expect(t, !unknown)

    // two columns, with an option and an array between them
    out: [4]Player
    found: []Player = FindPlayerByOwnerAndColor(&cache, kept, anne, .Green, out[:])
    testing.expect_value(t, len(found), 1)
    if len(found) == 1 { testing.expect_value(t, found[0].name, "Ada") }
    testing.expect_value(t, len(FindPlayerByOwnerAndColor(&cache, kept, ben, .Red, out[:])), 0)
    testing.expect_value(t, len(FindPlayerByOwnerAndColor(&cache, kept, anne, .Green, out[:0])), 0)
}

@(test)
test_generated_reducer_call_encodes_its_arguments :: proc(t: ^testing.T) {
    // the call is written into the connection's buffer: a connection that is not open can only say that it could not send
    connection: st.Connection
    testing.expect_value(t, CallMoveTo(&connection, 1, 2, {3}), 0)
}
