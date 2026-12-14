package spacetimedb_module

// Views and procedures, the functions of a module besides its reducers.
//
// A view is a query that clients subscribe to like a table. It reads tables and gives the rows one by one; the database runs it again when what it read has changed. One that is not anonymous is
// run for each caller and sees who that is, an anonymous one is the same for everybody.
//
//     module.ViewAddOf(m, "leaders", Board, leaders, anonymous = true)     // rows of the type Board, the one the table `board` was made from
//
//     leaders :: proc(ctx: ^module.ViewContext) {
//         module.TableScan(board, ctx, proc(user: rawptr, row: ^bsatn.Reader) -> bool {
//             entry: Board
//             if !bsatn.ReadValue(row, &entry) { return false }
//             if entry.points >= 20 { module.ViewRowOf((^module.ViewContext)(user), entry) }
//             return true
//         })
//     }
//
// A procedure is called like a reducer and answers with a value. It is no transaction: it reaches the tables between `TransactionBegin` and `TransactionCommit`. It cannot answer with an error;
// a panic ends the call and the caller is told that it failed.
//
//     module.ProcedureAddOf(m, "total", Nothing, Total, total)             // Nothing :: struct {}
//
//     total :: proc(ctx: ^module.ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer) {
//         if !module.TransactionBegin() { panic("no transaction") }
//         sum: Total = {count = module.TableCount(board)}
//         module.TransactionCommit()
//         bsatn.WriteValue(result, sum)
//     }

import "../bsatn"

MAX_VIEWS :: 16
MAX_PROCEDURES :: 16
RESULT_BUFFER :: 1 << 17            // the rows of a view, or what a procedure answers

// What a view knows, and the rows it has given (`ViewRow`)
ViewContext :: struct {
    sender: bsatn.Identity,         // who asks; zero in an anonymous view
    rows: bsatn.Writer,
    count: int,
}

ViewProc :: #type proc(ctx: ^ViewContext)

// The procedure reads its arguments from `args` and writes its answer into `result` (nothing for one that returns nothing)
ProcedureProc :: #type proc(ctx: ^ProcedureContext, args: ^bsatn.Reader, result: ^bsatn.Writer)

ProcedureContext :: ReducerContext

ViewDef :: struct {
    name: string,
    row: ColumnType,                // a row type of a table or a struct of the module
    call: ViewProc,
    anonymous: bool,
    index: int,                     // among the views of its kind: the number the database calls it by
    key: string,                    // the column that tells the rows apart, "" when none does
}

ProcedureDef :: struct {
    name: string,
    columns: [MAX_COLUMNS]Column,   // its parameters
    column_count: int,
    returns: ColumnType,
    element: ColumnType,            // of what it returns, for `.ARRAY` and `.OPTION`
    call: ProcedureProc,
}

@(private)
result_buffer: [RESULT_BUFFER]u8

// The type of the rows of a table, for a view that gives some of them (or a procedure that returns one)
TableRowType :: proc(table: Table) -> ColumnType {
    return ColumnType(int(ColumnType.TABLE_ROW) + table.index)
}

// Adds a view that gives rows of the table `rows`; `ViewAddOf` takes an Odin type instead. `key` names a column that is different in every row: a client then sees a row that changed as an
// update, not as one row gone and another one come.
ViewAdd :: proc(m: ^Module, name: string, rows: Table, call: ViewProc, anonymous: bool = false, key: string = "") {
    if rows.index < 0 || rows.index >= m.table_count {
        fail(m, "view `", name, "`: its table does not exist")
        return
    }
    viewAddTyped(m, name, TableRowType(rows), call, anonymous, key)
}

@(private)
viewAddTyped :: proc(m: ^Module, name: string, row: ColumnType, call: ViewProc, anonymous: bool, key: string) {
    if m.view_count >= MAX_VIEWS {
        fail(m, "view `", name, "`: there are more views than MAX_VIEWS")
        return
    }
    if key != "" {
        columns: []Column
        if row >= .TABLE_ROW {
            table: ^TableDef = &m.tables[int(row) - int(ColumnType.TABLE_ROW)]
            columns = table.columns[:table.column_count]
        } else {
            type: ^TypeDef = &m.types[int(row) - int(ColumnType.CUSTOM)]
            columns = type.columns[:type.count]
        }
        found: bool
        for column in columns { found ||= column.name == key }
        if !found {
            fail(m, "view `", name, "`: its rows have no column `", key, "`")
            return
        }
    }
    index: int
    for view in m.views[:m.view_count] {
        if view.anonymous == anonymous { index += 1 }
    }
    m.views[m.view_count] = {name = name, row = row, call = call, anonymous = anonymous, index = index, key = key}
    m.view_count += 1
}

// Adds a procedure; `returns` is `.NOTHING` for one without an answer. `ProcedureAddOf` takes Odin types instead.
ProcedureAdd :: proc(m: ^Module, name: string, parameters: []Column, call: ProcedureProc, returns: ColumnType = .NOTHING, element: ColumnType = .NOTHING) {
    if m.procedure_count >= MAX_PROCEDURES || len(parameters) > MAX_COLUMNS {
        fail(m, "procedure `", name, "`: more procedures than MAX_PROCEDURES or more parameters than MAX_COLUMNS")
        return
    }
    procedure: ^ProcedureDef = &m.procedures[m.procedure_count]
    procedure^ = {name = name, column_count = len(parameters), returns = returns, element = element, call = call}
    for column, i in parameters { procedure.columns[i] = column }
    m.procedure_count += 1
}

// Gives a row of a view: the BSATN of a whole row
ViewRow :: proc(ctx: ^ViewContext, row: []u8) {
    bsatn.WriteRaw(&ctx.rows, row)
    ctx.count += 1
}

// The same for a value of the row type
ViewRowOf :: proc(ctx: ^ViewContext, row: any) {
    bsatn.WriteValue(&ctx.rows, row)
    ctx.count += 1
}

// Starts the transaction in which a procedure reads and writes tables; false when the database refuses (one is open already)
TransactionBegin :: proc() -> bool {
    timestamp: i64
    return host_transaction_begin(&timestamp) == 0
}

// Keeps what the transaction did; false when the database could not
TransactionCommit :: proc() -> bool {
    return host_transaction_commit() == 0
}

// Undoes what the transaction did
TransactionAbort :: proc() {
    host_transaction_abort()
}

// ---- the calls ---------------------------------------------------------------------------------------------------------------------------------------------------

// Runs a view and writes its answer: a header that says "rows follow", their number and the rows. 2 is the code for that format.
@(private)
callView :: proc(id: u32, anonymous: bool, sender: bsatn.Identity, sink: BytesSink) -> i32 {
    for &view in module.views[:module.view_count] {
        if view.anonymous != anonymous || view.index != int(id) { continue }
        ctx: ViewContext = {sender = sender, rows = bsatn.WriterMake(result_buffer[5:])}
        view.call(&ctx)
        free_all(context.allocator)
        if bsatn.WriterFailed(&ctx.rows) {
            sinkWrite(sink, transmute([]u8)string("the rows of the view are bigger than RESULT_BUFFER"))
            return 1
        }
        header: bsatn.Writer = bsatn.WriterMake(result_buffer[:5])
        bsatn.WriteTag(&header, 0)                  // rows follow
        bsatn.WriteLength(&header, ctx.count)
        sinkWrite(sink, result_buffer[:5 + ctx.rows.length])
        return 2
    }
    return 1
}

@(export)
__call_view__ :: proc "c" (id: u32, sender_0: u64, sender_1: u64, sender_2: u64, sender_3: u64, args: BytesSource, sink: BytesSink) -> i32 {
    context = moduleContext()
    ensureDefined()
    return callView(id, false, identityOf({sender_0, sender_1, sender_2, sender_3}), sink)
}

@(export)
__call_view_anon__ :: proc "c" (id: u32, args: BytesSource, sink: BytesSink) -> i32 {
    context = moduleContext()
    ensureDefined()
    return callView(id, true, {}, sink)
}

@(export)
__call_procedure__ :: proc "c" (id: u32, sender_0: u64, sender_1: u64, sender_2: u64, sender_3: u64, connection_0: u64, connection_1: u64, timestamp: u64, args: BytesSource, sink: BytesSink) -> i32 {
    context = moduleContext()
    ensureDefined()
    if int(id) >= module.procedure_count { panic("there is no such procedure") }
    ctx: ProcedureContext = {
        sender = identityOf({sender_0, sender_1, sender_2, sender_3}), connection = connectionOf({connection_0, connection_1}),
        timestamp = bsatn.Timestamp(timestamp), allocator = context.allocator,
    }
    bytes, ok := readArguments(args)
    if !ok { panic("the arguments are too big or could not be read") }
    reader: bsatn.Reader = bsatn.ReaderMake(bytes)
    result: bsatn.Writer = bsatn.WriterMake(result_buffer[:])
    module.procedures[id].call(&ctx, &reader, &result)
    free_all(context.allocator)
    if bsatn.WriterFailed(&result) { panic("the answer of the procedure is bigger than RESULT_BUFFER") }
    sinkWrite(sink, bsatn.WriterBytes(&result))
    return 0
}
