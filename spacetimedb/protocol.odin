package spacetimedb

// The websocket protocol v2 of SpacetimeDB (`v2.bsatn.spacetimedb`, spacetimedb/SpacetimeDB/crates/client-api-messages/src/websocket/v2.rs): the messages a client sends and the ones it
// receives, as BSATN. Encoding writes into a Writer of the caller. Decoding (`ServerMessageDecode`) gives a `ServerMessage` whose strings and byte slices point into the frame that was
// decoded (keep the frame until you are done with the message); the arrays of it (the tables of an update) are made with the `allocator` you pass: an arena that is cleared after every message is
// the way (nothing here keeps a pointer between two messages).
//
// A server frame starts with one byte of compression (0: none): ask for `compression=None` when connecting (connection.odin does) and `ServerFrame` strips the byte.

import "base:runtime"
import "core:testing"

PROTOCOL_V2 :: "v2.bsatn.spacetimedb"
// Version 3 has the same messages and lets the server put several of them, one after the other, into one websocket frame (see ServerMessageDecodeNext)
PROTOCOL_V3 :: "v3.bsatn.spacetimedb"

COMPRESSION_NONE :: u8(0)
COMPRESSION_BROTLI :: u8(1)
COMPRESSION_GZIP :: u8(2)

// ---- what the client sends -----------------------------------------------------------------------------------------------------------------------------------

// Registers a set of queries (`SELECT * FROM table WHERE ...`, one SELECT each) under `query_set_id` (yours, unique in the connection); the answer is a SubscribeApplied with the rows that match
// and then a TransactionUpdate for every change.
EncodeSubscribe :: proc(writer: ^Writer, request_id: u32, query_set_id: u32, queries: []string) {
    WriteTag(writer, 0)
    WriteU32(writer, request_id)
    WriteU32(writer, query_set_id)
    WriteLength(writer, len(queries))
    for query in queries { WriteString(writer, query) }
}

EncodeUnsubscribe :: proc(writer: ^Writer, request_id: u32, query_set_id: u32, send_dropped_rows: bool = false) {
    WriteTag(writer, 1)
    WriteU32(writer, request_id)
    WriteU32(writer, query_set_id)
    WriteU8(writer, 1 if send_dropped_rows else 0)
}

// A query that is run once, no updates follow: the answer is a OneOffQueryResult with the same request_id
EncodeOneOffQuery :: proc(writer: ^Writer, request_id: u32, query: string) {
    WriteTag(writer, 2)
    WriteU32(writer, request_id)
    WriteString(writer, query)
}

// A call of a reducer: `args` is the BSATN of its arguments as a product (the fields one after the other)
EncodeCallReducer :: proc(writer: ^Writer, request_id: u32, reducer: string, args: []u8) {
    WriteTag(writer, 3)
    WriteU32(writer, request_id)
    WriteU8(writer, 0)                      // flags: default
    WriteString(writer, reducer)
    WriteBytes(writer, args)
}

EncodeCallProcedure :: proc(writer: ^Writer, request_id: u32, procedure: string, args: []u8) {
    WriteTag(writer, 4)
    WriteU32(writer, request_id)
    WriteU8(writer, 0)
    WriteString(writer, procedure)
    WriteBytes(writer, args)
}

// Several subscriptions in one step (every one of them is applied at the same moment of the database)
EncodeSubscribeBatch :: proc(writer: ^Writer, request_id: u32, query_set_ids: []u32, queries: [][]string) {
    WriteTag(writer, 5)
    WriteU32(writer, request_id)
    WriteLength(writer, len(query_set_ids))
    for id, i in query_set_ids {
        WriteU32(writer, id)
        WriteLength(writer, len(queries[i]))
        for query in queries[i] { WriteString(writer, query) }
    }
}

// ---- what the client receives ----------------------------------------------------------------------------------------------------------------------------

// A list of rows of one table: BSATN rows one after the other, `data`, and how to cut them: all the same size (`fixed_size`), or the start of each in `offsets`
RowList :: struct {
    fixed_size: u16,
    offsets: []u64,
    data: []u8,
}

RowListCount :: proc(list: RowList) -> int {
    if list.fixed_size > 0 { return len(list.data) / int(list.fixed_size) }
    return len(list.offsets)
}

// The bytes of the row `index` (one row of the table, BSATN of its product), a slice of the frame
RowListRow :: proc(list: RowList, index: int) -> []u8 {
    count: int = RowListCount(list)
    if index < 0 || index >= count { return nil }
    if list.fixed_size > 0 {
        size: int = int(list.fixed_size)
        return list.data[index * size:(index + 1) * size]
    }
    start: int = int(list.offsets[index])
    end: int = int(list.offsets[index + 1]) if index + 1 < len(list.offsets) else len(list.data)
    if start > end || end > len(list.data) { return nil }
    return list.data[start:end]
}

TableRows :: struct {
    table: string,
    rows: RowList,
}

QueryRows :: struct {
    tables: []TableRows,
}

// The changes of one table in a transaction. An event table has only `events` (in `inserts`, with `event` true): rows that are told once and not kept.
TableUpdate :: struct {
    table: string,
    event: bool,
    inserts: RowList,
    deletes: RowList,
}

QuerySetUpdate :: struct {
    query_set_id: u32,
    tables: []TableUpdate,
}

TransactionUpdate :: struct {
    query_sets: []QuerySetUpdate,
}

InitialConnection :: struct {
    identity: Identity,
    connection_id: ConnectionId,
    token: string,
}

SubscribeApplied :: struct {
    request_id: u32,
    query_set_id: u32,
    rows: QueryRows,
}

UnsubscribeApplied :: struct {
    request_id: u32,
    query_set_id: u32,
    has_rows: bool,
    rows: QueryRows,
}

SubscriptionError :: struct {
    request_id: u32,
    has_request_id: bool,
    query_set_id: u32,
    error: string,
}

OneOffQueryResult :: struct {
    request_id: u32,
    ok: bool,
    rows: QueryRows,
    error: string,
}

ReducerOutcomeKind :: enum u8 {
    OK,                 // it ran: `value` is what it returned and `update` the changes it made to what this client subscribed to
    OK_EMPTY,           // it ran and changed nothing that matters here
    ERROR,              // it refused: `value` is the BSATN of its error (usually a string)
    INTERNAL_ERROR,     // the host could not run it: `message`
}

ReducerResult :: struct {
    request_id: u32,
    timestamp: Timestamp,
    outcome: ReducerOutcomeKind,
    value: []u8,
    message: string,
    update: TransactionUpdate,
}

ProcedureResult :: struct {
    request_id: u32,
    timestamp: Timestamp,
    duration: TimeDuration,
    returned: bool,
    value: []u8,
    message: string,
}

SubscribeSetResult :: struct {
    query_set_id: u32,
    ok: bool,
    rows: QueryRows,
    error: string,
}

SubscribeBatchApplied :: struct {
    request_id: u32,
    results: []SubscribeSetResult,
}

ServerMessage :: union {
    InitialConnection,
    SubscribeApplied,
    UnsubscribeApplied,
    SubscriptionError,
    TransactionUpdate,
    OneOffQueryResult,
    ReducerResult,
    ProcedureResult,
    SubscribeBatchApplied,
}

// A frame that came over the socket: the first byte says how it is compressed. `ok` is false for a compressed frame (gzip: `ServerFrameInflate`) or an empty one.
ServerFrame :: proc(frame: []u8) -> (body: []u8, ok: bool) {
    if len(frame) == 0 || frame[0] != COMPRESSION_NONE { return nil, false }
    return frame[1:], true
}

// Decodes one message (the body of a frame, see ServerFrame). `ok` false: the bytes are not a message of this protocol. The arrays are made with `allocator`.
ServerMessageDecode :: proc(body: []u8, allocator: runtime.Allocator) -> (message: ServerMessage, ok: bool) {
    message, _, ok = ServerMessageDecodeNext(body, allocator)
    return
}

// The same for a frame of protocol v3, which holds one or more messages: decodes the first and gives the bytes that follow it (empty after the last one; a v2 frame has just one message).
ServerMessageDecodeNext :: proc(body: []u8, allocator: runtime.Allocator) -> (message: ServerMessage, rest: []u8, ok: bool) {
    reader: Reader = ReaderMake(body)
    tag: u8 = ReadTag(&reader)
    switch tag {
    case 0:
        initial: InitialConnection = {identity = ReadIdentity(&reader), connection_id = ReadConnectionId(&reader)}
        initial.token = ReadString(&reader)
        message = initial
    case 1:
        applied: SubscribeApplied = {request_id = ReadU32(&reader), query_set_id = ReadU32(&reader)}
        applied.rows = readQueryRows(&reader, allocator)
        message = applied
    case 2:
        applied: UnsubscribeApplied = {request_id = ReadU32(&reader), query_set_id = ReadU32(&reader)}
        applied.has_rows = ReadTag(&reader) == 0
        if applied.has_rows { applied.rows = readQueryRows(&reader, allocator) }
        message = applied
    case 3:
        error: SubscriptionError
        error.has_request_id = ReadTag(&reader) == 0
        value: u32 = ReadU32(&reader) if error.has_request_id else 0
        error.request_id = value
        error.query_set_id = ReadU32(&reader)
        error.error = ReadString(&reader)
        message = error
    case 4:
        message = readTransactionUpdate(&reader, allocator)
    case 5:
        result: OneOffQueryResult = {request_id = ReadU32(&reader)}
        result.ok = ReadTag(&reader) == 0
        if result.ok { result.rows = readQueryRows(&reader, allocator) } else { result.error = ReadString(&reader) }
        message = result
    case 6:
        result: ReducerResult = {request_id = ReadU32(&reader), timestamp = Timestamp(ReadI64(&reader))}
        switch ReadTag(&reader) {
        case 0:
            result.outcome = .OK
            result.value = ReadBytes(&reader)
            result.update = readTransactionUpdate(&reader, allocator)
        case 1: result.outcome = .OK_EMPTY
        case 2:
            result.outcome = .ERROR
            result.value = ReadBytes(&reader)
        case 3:
            result.outcome = .INTERNAL_ERROR
            result.message = ReadString(&reader)
        case: reader.failed = true
        }
        message = result
    case 7:
        result: ProcedureResult
        switch ReadTag(&reader) {
        case 0:
            result.returned = true
            result.value = ReadBytes(&reader)
        case 1: result.message = ReadString(&reader)
        case: reader.failed = true
        }
        result.timestamp = Timestamp(ReadI64(&reader))
        result.duration = TimeDuration(ReadI64(&reader))
        result.request_id = ReadU32(&reader)
        message = result
    case 8:
        batch: SubscribeBatchApplied = {request_id = ReadU32(&reader)}
        count: int = ReadLength(&reader, 5)
        batch.results = make([]SubscribeSetResult, count, allocator)
        for i in 0 ..< count {
            batch.results[i].query_set_id = ReadU32(&reader)
            batch.results[i].ok = ReadTag(&reader) == 0
            if batch.results[i].ok { batch.results[i].rows = readQueryRows(&reader, allocator) } else { batch.results[i].error = ReadString(&reader) }
        }
        message = batch
    case:
        return nil, nil, false
    }
    return message, body[reader.at:], !ReaderFailed(&reader)
}

@(private)
readRowList :: proc(reader: ^Reader, allocator: runtime.Allocator) -> RowList {
    list: RowList
    switch ReadTag(reader) {
    case 0:
        list.fixed_size = ReadU16(reader)
    case 1:
        count: int = ReadLength(reader, 8)
        list.offsets = make([]u64, count, allocator)
        for i in 0 ..< count { list.offsets[i] = ReadU64(reader) }
    case:
        reader.failed = true
    }
    list.data = ReadBytes(reader)
    return list
}

@(private)
readQueryRows :: proc(reader: ^Reader, allocator: runtime.Allocator) -> QueryRows {
    count: int = ReadLength(reader, 6)
    rows: QueryRows = {tables = make([]TableRows, count, allocator)}
    for i in 0 ..< count {
        rows.tables[i].table = ReadString(reader)
        rows.tables[i].rows = readRowList(reader, allocator)
    }
    return rows
}

@(private)
readTransactionUpdate :: proc(reader: ^Reader, allocator: runtime.Allocator) -> TransactionUpdate {
    sets: int = ReadLength(reader, 8)
    update: TransactionUpdate = {query_sets = make([]QuerySetUpdate, sets, allocator)}
    for i in 0 ..< sets {
        update.query_sets[i].query_set_id = ReadU32(reader)
        // the server may send several updates of one table: they are kept as they come, in a table update each
        entries: [dynamic]TableUpdate
        entries.allocator = allocator
        tables: int = ReadLength(reader, 8)
        for _ in 0 ..< tables {
            name: string = ReadString(reader)
            rows: int = ReadLength(reader, 1)
            for _ in 0 ..< rows {
                entry: TableUpdate = {table = name}
                switch ReadTag(reader) {
                case 0:
                    entry.inserts = readRowList(reader, allocator)
                    entry.deletes = readRowList(reader, allocator)
                case 1:
                    entry.event = true
                    entry.inserts = readRowList(reader, allocator)
                case:
                    reader.failed = true
                }
                append(&entries, entry)
            }
        }
        update.query_sets[i].tables = entries[:]
    }
    return update
}

// ============================================================ tests

@(test)
test_client_messages_are_encoded_as_the_protocol_has_them :: proc(t: ^testing.T) {
    buffer: [128]u8
    writer: Writer = WriterMake(buffer[:])
    queries: [1]string = {"SELECT * FROM person"}
    EncodeSubscribe(&writer, 7, 1, queries[:])
    bytes: []u8 = WriterBytes(&writer)
    testing.expect_value(t, bytes[0], 0)                       // the tag of Subscribe
    reader: Reader = ReaderMake(bytes[1:])
    testing.expect_value(t, ReadU32(&reader), 7)
    testing.expect_value(t, ReadU32(&reader), 1)
    testing.expect_value(t, ReadLength(&reader), 1)
    testing.expect_value(t, ReadString(&reader), "SELECT * FROM person")
    WriterReset(&writer)
    arguments: [32]u8
    args: Writer = WriterMake(arguments[:])
    WriteString(&args, "Ada")
    EncodeCallReducer(&writer, 9, "add", WriterBytes(&args))
    reader = ReaderMake(WriterBytes(&writer))
    testing.expect_value(t, ReadTag(&reader), 3)
    testing.expect_value(t, ReadU32(&reader), 9)
    testing.expect_value(t, ReadU8(&reader), 0)                // flags
    testing.expect_value(t, ReadString(&reader), "add")
    testing.expect_value(t, len(ReadBytes(&reader)), 4 + 3)
}

@(test)
test_server_messages_are_decoded_from_frames :: proc(t: ^testing.T) {
    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    buffer: [512]u8
    // an InitialConnection
    writer: Writer = WriterMake(buffer[:])
    WriteU8(&writer, COMPRESSION_NONE)
    WriteTag(&writer, 0)
    identity: Identity
    identity[0], identity[1], identity[2] = 1, 2, 3
    WriteIdentity(&writer, identity)
    connection: ConnectionId
    connection[0], connection[1], connection[2] = 9, 8, 7
    WriteConnectionId(&writer, connection)
    WriteString(&writer, "token-text")
    body, framed := ServerFrame(WriterBytes(&writer))
    testing.expect(t, framed)
    message, ok := ServerMessageDecode(body, allocator)
    testing.expect(t, ok)
    initial, is_initial := message.(InitialConnection)
    testing.expect(t, is_initial && initial.identity == identity && initial.connection_id == connection && initial.token == "token-text")
    // a compressed frame is refused, a truncated message is not a message
    compressed_frame: [2]u8 = {COMPRESSION_BROTLI, 0}
    _, compressed := ServerFrame(compressed_frame[:])
    testing.expect(t, !compressed)
    _, truncated := ServerMessageDecode(body[:10], allocator)
    testing.expect(t, !truncated)
    // a TransactionUpdate: one query set, the table person with an insert (two rows of fixed size 4) and a delete
    WriterReset(&writer)
    WriteTag(&writer, 4)
    WriteLength(&writer, 1)
    WriteU32(&writer, 1)                    // query set id
    WriteLength(&writer, 1)                 // tables
    WriteString(&writer, "person")
    WriteLength(&writer, 1)                 // row updates of the table
    WriteTag(&writer, 0)                    // persistent
    WriteTag(&writer, 0)                    // inserts: FixedSize
    WriteU16(&writer, 4)
    WriteBytes(&writer, {1, 0, 0, 0, 2, 0, 0, 0})
    WriteTag(&writer, 1)                    // deletes: RowOffsets
    WriteLength(&writer, 1)
    WriteU64(&writer, 0)
    WriteBytes(&writer, {9, 9})
    message, ok = ServerMessageDecode(WriterBytes(&writer), allocator)
    testing.expect(t, ok)
    update, is_update := message.(TransactionUpdate)
    testing.expect(t, is_update && len(update.query_sets) == 1 && len(update.query_sets[0].tables) == 1)
    table: TableUpdate = update.query_sets[0].tables[0]
    testing.expect_value(t, table.table, "person")
    testing.expect_value(t, RowListCount(table.inserts), 2)
    testing.expect_value(t, RowListRow(table.inserts, 1)[0], 2)
    testing.expect_value(t, RowListCount(table.deletes), 1)
    testing.expect_value(t, len(RowListRow(table.deletes, 0)), 2)
    testing.expect(t, RowListRow(table.inserts, 2) == nil)
    // a reducer result that failed
    WriterReset(&writer)
    WriteTag(&writer, 6)
    WriteU32(&writer, 5)
    WriteI64(&writer, 123456)
    WriteTag(&writer, 3)
    WriteString(&writer, "no such reducer")
    message, ok = ServerMessageDecode(WriterBytes(&writer), allocator)
    result, is_result := message.(ReducerResult)
    testing.expect(t, ok && is_result && result.request_id == 5 && result.outcome == .INTERNAL_ERROR && result.message == "no such reducer" && result.timestamp == 123456)
    // a tag that is not a message
    unknown_bytes: [1]u8 = {200}
    _, unknown := ServerMessageDecode(unknown_bytes[:], allocator)
    testing.expect(t, !unknown)
}

// Protocol v3: one frame holds several messages one after the other. They come out in order, the bytes after the last are empty, and a frame of v2 (one message) is the same case.
@(test)
test_a_frame_of_protocol_v3_holds_several_messages :: proc(t: ^testing.T) {
    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    buffer: [512]u8
    writer: Writer = WriterMake(buffer[:])
    WriteTag(&writer, 6)                    // ReducerResult, failed
    WriteU32(&writer, 5)
    WriteI64(&writer, 1)
    WriteTag(&writer, 3)
    WriteString(&writer, "first")
    WriteTag(&writer, 1)                    // SubscribeApplied without tables
    WriteU32(&writer, 7)
    WriteU32(&writer, 8)
    WriteLength(&writer, 0)
    WriteTag(&writer, 6)                    // another ReducerResult
    WriteU32(&writer, 6)
    WriteI64(&writer, 2)
    WriteTag(&writer, 3)
    WriteString(&writer, "third")

    rest: []u8 = WriterBytes(&writer)
    first, first_rest, first_ok := ServerMessageDecodeNext(rest, allocator)
    result, is_result := first.(ReducerResult)
    testing.expect(t, first_ok && is_result && result.request_id == 5 && result.message == "first")
    second, second_rest, second_ok := ServerMessageDecodeNext(first_rest, allocator)
    applied, is_applied := second.(SubscribeApplied)
    testing.expect(t, second_ok && is_applied && applied.request_id == 7 && applied.query_set_id == 8)
    third, third_rest, third_ok := ServerMessageDecodeNext(second_rest, allocator)
    last, is_last := third.(ReducerResult)
    testing.expect(t, third_ok && is_last && last.request_id == 6 && last.message == "third")
    testing.expect_value(t, len(third_rest), 0)

    // the old call decodes the first message of a frame, a cut second message is not read as a whole frame
    again, again_ok := ServerMessageDecode(WriterBytes(&writer), allocator)
    _, is_again := again.(ReducerResult)
    testing.expect(t, again_ok && is_again)
    _, _, cut_ok := ServerMessageDecodeNext(second_rest[:6], allocator)
    testing.expect(t, !cut_ok)
}

@(test)
test_procedure_and_batch_messages_are_encoded :: proc(t: ^testing.T) {
    buffer: [128]u8
    writer: Writer = WriterMake(buffer[:])
    EncodeCallProcedure(&writer, 4, "score", {1, 2})
    reader: Reader = ReaderMake(WriterBytes(&writer))
    testing.expect_value(t, ReadTag(&reader), 4)
    testing.expect_value(t, ReadU32(&reader), 4)
    testing.expect_value(t, ReadU8(&reader), 0)
    testing.expect_value(t, ReadString(&reader), "score")
    WriterReset(&writer)
    ids: [2]u32 = {5, 6}
    first, second: [1]string = {"SELECT * FROM a"}, {"SELECT * FROM b"}
    sets: [2][]string = {first[:], second[:]}
    EncodeSubscribeBatch(&writer, 3, ids[:], sets[:])
    reader = ReaderMake(WriterBytes(&writer))
    testing.expect_value(t, ReadTag(&reader), 5)
    testing.expect_value(t, ReadU32(&reader), 3)
    testing.expect_value(t, ReadLength(&reader, 1), 2)
    testing.expect_value(t, ReadU32(&reader), 5)
}
