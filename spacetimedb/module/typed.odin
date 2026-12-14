package spacetimedb_module

// Tables, types and reducer arguments described by Odin types, so that each is declared once:
//
//     Team :: enum { Red, Blue }
//     Unit :: struct {
//         id: u64             `st:"key,auto"`,
//         team: Team          `st:"index"`,
//         path: []Position,
//         target: Maybe(Position),
//     }
//     units = module.TableAddOf(m, "unit", Unit, public = true)
//     module.ReducerAddOf(m, "spawn", Spawn, spawn)       // Spawn :: struct { team: Team, at: Position }
//
//     spawn :: proc(ctx: ^module.ReducerContext, args: ^bsatn.Reader) -> string {
//         spawn: Spawn
//         if !bsatn.ReadValue(args, &spawn) { return "the arguments are wrong" }
//         unit: Unit = {team = spawn.team}
//         return module.TableInsertOf(units, &unit)       // `unit.id` now holds the number the database gave
//     }
//
// The column types are those of bsatn.WriteValue. A union of several named types is a column too (`Shape :: union #no_nil { Empty, Circle, Label }`, `Empty :: struct {}` carries nothing): use
// `#no_nil`, a nil union cannot be written. The words of a field's `st` tag: `key` (the primary key), `auto` (numbered by the database), `unique`, `index` (a btree index of this column) and
// `schedule=<reducer>` (on a bsatn.ScheduleAt field of a scheduled table). `TableOptions` adds what a tag cannot say, an index over several columns.

import "base:runtime"
import "core:mem"
import "core:reflect"
import "core:strings"
import "../bsatn"

@(private)
typed_buffer: [ROW_BUFFER]u8

// The column type of a field of this Odin type; an enum or a struct is added to the module the first time. `ok` false for a type that no column can hold.
@(private)
columnOf :: proc(m: ^Module, info: ^runtime.Type_Info, depth: int) -> (type: ColumnType, element: ColumnType, ok: bool) {
    switch info.id {
    case bsatn.Identity: return .IDENTITY, {}, true
    case bsatn.ConnectionId: return .CONNECTION_ID, {}, true
    case bsatn.Timestamp: return .TIMESTAMP, {}, true
    case bsatn.TimeDuration: return .TIME_DURATION, {}, true
    case bsatn.ScheduleAt: return .SCHEDULE_AT, {}, true
    case [32]u8: return .U256, {}, true
    }
    if depth > 8 { return }         // a type that holds itself through a slice has no description
    // a distinct type is the column of what it is made of
    switch runtime.type_info_base(info).id {
    case string: return .STRING, {}, true
    case bool: return .BOOL, {}, true
    case i8: return .I8, {}, true
    case u8: return .U8, {}, true
    case i16: return .I16, {}, true
    case u16: return .U16, {}, true
    case i32: return .I32, {}, true
    case u32: return .U32, {}, true
    case i64: return .I64, {}, true
    case u64: return .U64, {}, true
    case i128: return .I128, {}, true
    case u128: return .U128, {}, true
    case f32: return .F32, {}, true
    case f64: return .F64, {}, true
    }
    #partial switch variant in runtime.type_info_base(info).variant {
    case ^runtime.Type_Info_Slice:
        item, _, item_ok := columnOf(m, variant.elem, depth + 1)
        if !item_ok || item == .ARRAY || item == .OPTION { return }
        return .ARRAY, item, true
    case ^runtime.Type_Info_Union:
        if len(variant.variants) != 1 {
            custom, added := customOf(m, info, depth)
            return custom, {}, added
        }
        item, _, item_ok := columnOf(m, variant.variants[0], depth + 1)
        if !item_ok || item == .ARRAY || item == .OPTION { return }
        return .OPTION, item, true
    case ^runtime.Type_Info_Enum, ^runtime.Type_Info_Struct:
        custom, added := customOf(m, info, depth)
        return custom, {}, added
    }
    return
}

@(private)
customOf :: proc(m: ^Module, info: ^runtime.Type_Info, depth: int) -> (type: ColumnType, ok: bool) {
    // the row type of a table that was made from this struct, else a type the module has already
    for i in 0 ..< m.table_count {
        if m.tables[i].row_id == info.id { return TableRowType({index = i}), true }
    }
    for i in 0 ..< m.type_count {
        if m.types[i].id == info.id { return ColumnType(int(ColumnType.CUSTOM) + i), true }
    }
    // clients know a type by its name
    named, is_named := info.variant.(^runtime.Type_Info_Named)
    if !is_named { return }
    #partial switch variant in runtime.type_info_base(info).variant {
    case ^runtime.Type_Info_Enum:
        type = TypeAddEnum(m, named.name, variant.names)
    case ^runtime.Type_Info_Struct:
        if .raw_union in variant.flags || int(variant.field_count) > MAX_COLUMNS { return }
        columns: [MAX_COLUMNS]Column
        for i in 0 ..< int(variant.field_count) {
            field_type, element, field_ok := columnOf(m, variant.types[i], depth + 1)
            if !field_ok {
                fail(m, "`", named.name, ".", variant.names[i], "`: a field of this type cannot be a column")
                return
            }
            columns[i] = {variant.names[i], field_type, element}
        }
        type = TypeAddStruct(m, named.name, columns[:variant.field_count])
    case ^runtime.Type_Info_Union:
        if len(variant.variants) > MAX_COLUMNS {
            fail(m, "union `", named.name, "`: more variants than MAX_COLUMNS")
            return
        }
        variants: [MAX_COLUMNS]Column
        for candidate, i in variant.variants {
            // the clients know a variant by the name of its type
            variant_named, has_name := candidate.variant.(^runtime.Type_Info_Named)
            if !has_name {
                fail(m, "union `", named.name, "`: a variant needs a named type, such as `Radius :: distinct f32`")
                return
            }
            variants[i] = {name = variant_named.name}
            record, is_struct := runtime.type_info_base(candidate).variant.(^runtime.Type_Info_Struct)
            if is_struct && record.field_count == 0 { continue }       // it carries nothing
            field_type, element, field_ok := columnOf(m, candidate, depth + 1)
            if !field_ok {
                fail(m, "union `", named.name, "`: what `", variant_named.name, "` carries cannot be a column")
                return
            }
            variants[i] = {variant_named.name, field_type, element}
        }
        type = TypeAddUnion(m, named.name, variants[:len(variant.variants)])
    case:
        return
    }
    if m.failed { return type, false }
    m.types[int(type) - int(ColumnType.CUSTOM)].id = info.id
    return type, true
}

@(private)
typeName :: proc(id: typeid) -> string {
    named, is_named := type_info_of(id).variant.(^runtime.Type_Info_Named)
    return named.name if is_named else "a struct without a name"
}

// The columns of the fields of a struct; false (and `m.failed`) when one of them cannot be a column
@(private)
columnsOf :: proc(m: ^Module, row: typeid, columns: ^[MAX_COLUMNS]Column) -> (count: int, ok: bool) {
    fields := reflect.struct_fields_zipped(row)
    if len(fields) > MAX_COLUMNS {
        fail(m, "`", typeName(row), "`: more fields than MAX_COLUMNS")
        return 0, false
    }
    for field, i in fields {
        type, element, field_ok := columnOf(m, field.type, 0)
        if !field_ok {
            // a struct inside has already said which of its fields it was
            fail(m, "`", typeName(row), ".", field.name, "`: a field of this type cannot be a column")
            return 0, false
        }
        columns[i] = {field.name, type, element}
    }
    return len(fields), true
}

// Adds a table whose rows are a struct (see the head of this file for the tags). A field that cannot be a column, or a word that is not one of the tags, fails the module.
TableAddOf :: proc(m: ^Module, name: string, $Row: typeid, public: bool = false, options: TableOptions = {}) -> Table {
    return tableAddTyped(m, name, Row, public, options)
}

// The work of TableAddOf: not generic, so that a module that does not call it still compiles this file as a whole (`-vet`)
@(private)
tableAddTyped :: proc(m: ^Module, name: string, row: typeid, public: bool, options: TableOptions) -> Table {
    columns: [MAX_COLUMNS]Column
    count, ok := columnsOf(m, row, &columns)
    if !ok { return {index = -1} }

    unique: [MAX_COLUMNS]int
    unique_count: int
    single: [MAX_INDEXES][1]int
    indexes: [MAX_INDEXES]Index
    index_count: int
    primary_key: int = -1
    merged: TableOptions = options
    for field, i in reflect.struct_fields_zipped(row) {
        words: string = reflect.struct_tag_get(field.tag, "st")
        for word in strings.split_iterator(&words, ",") {
            switch {
            case word == "key": primary_key = i
            case word == "auto":
                if merged.has_auto_increment { fail(m, "table `", name, "`: only one column can be numbered by the database, `", columns[i].name, "` is the second") }
                merged.auto_increment, merged.has_auto_increment = i, true
            case word == "unique":
                unique[unique_count] = i
                unique_count += 1
            case word == "index":
                if index_count >= MAX_INDEXES {
                    fail(m, "table `", name, "`: more indexes than MAX_INDEXES")
                    continue
                }
                single[index_count] = {i}
                indexes[index_count] = {columns = single[index_count][:]}
                index_count += 1
            case strings.has_prefix(word, "schedule=") && columns[i].type == .SCHEDULE_AT:
                merged.schedule_reducer, merged.schedule_column = word[len("schedule="):], i
            case:
                fail(m, "table `", name, "`: field `", columns[i].name, "` cannot have `", word, "` in its st tag")
            }
        }
    }
    for column in options.unique {
        if unique_count < MAX_COLUMNS {
            unique[unique_count] = column
            unique_count += 1
        }
    }
    for index in options.indexes {
        if index_count < MAX_INDEXES {
            indexes[index_count] = index
            index_count += 1
        } else {
            fail(m, "table `", name, "`: more indexes than MAX_INDEXES")
        }
    }
    // TableAdd copies what these slices hold
    merged.unique, merged.indexes = unique[:unique_count], indexes[:index_count]
    table: Table = TableAdd(m, name, columns[:count], public, primary_key, merged)
    if table.index >= 0 { m.tables[table.index].row_id = row }
    return table
}

// Adds a view whose rows are a struct: the one a table was made from (add the table first), or a type of its own
ViewAddOf :: proc(m: ^Module, name: string, $Row: typeid, call: ViewProc, anonymous: bool = false, key: string = "") {
    viewAddOfType(m, name, Row, call, anonymous, key)
}

@(private)
viewAddOfType :: proc(m: ^Module, name: string, row: typeid, call: ViewProc, anonymous: bool, key: string) {
    type, _, ok := columnOf(m, type_info_of(row), 0)
    if !ok || type < .CUSTOM {
        fail(m, "view `", name, "`: the rows of a view are a struct")
        return
    }
    viewAddTyped(m, name, type, call, anonymous, key)
}

// Adds a procedure whose arguments are the fields of a struct, and that answers with a value of `Returns` (`struct {}`: with nothing). It reads and writes them with bsatn.ReadValue and WriteValue.
ProcedureAddOf :: proc(m: ^Module, name: string, $Arguments, $Returns: typeid, call: ProcedureProc) {
    procedureAddOfTypes(m, name, Arguments, Returns, call)
}

@(private)
procedureAddOfTypes :: proc(m: ^Module, name: string, arguments: typeid, returns: typeid, call: ProcedureProc) {
    columns: [MAX_COLUMNS]Column
    count, ok := columnsOf(m, arguments, &columns)
    if !ok { return }
    type, element: ColumnType
    info: ^runtime.Type_Info = type_info_of(returns)
    record, is_struct := runtime.type_info_base(info).variant.(^runtime.Type_Info_Struct)
    if !is_struct || record.field_count > 0 {
        type, element, ok = columnOf(m, info, 0)
        if !ok {
            fail(m, "procedure `", name, "`: what it returns cannot be described")
            return
        }
    }
    ProcedureAdd(m, name, columns[:count], call, type, element)
}

// Adds a reducer whose arguments are the fields of a struct; it reads them with `bsatn.ReadValue(args, &value)`
ReducerAddOf :: proc(m: ^Module, name: string, $Arguments: typeid, call: ReducerProc, kind: ReducerKind = .NORMAL) {
    columns: [MAX_COLUMNS]Column
    count, ok := columnsOf(m, Arguments, &columns)
    if ok { ReducerAdd(m, name, columns[:count], call, kind) }
}

@(private)
encodeRow :: proc(row: any) -> (bytes: []u8, ok: bool) {
    writer: bsatn.Writer = bsatn.WriterMake(typed_buffer[:])
    bsatn.WriteValue(&writer, row)
    return bsatn.WriterBytes(&writer), !bsatn.WriterFailed(&writer)
}

// Inserts a struct as a row. "" or the text of the error. The automatic increment field of `row` then holds the number the database gave; the other fields are left as they are.
TableInsertOf :: proc(table: Table, row: ^$Row) -> string {
    return insertTyped(table, row^, row)
}

@(private)
insertTyped :: proc(table: Table, value: any, row: rawptr) -> string {
    bytes, fits := encodeRow(value)
    if !fits { return "the row does not fit" }
    generated, message := TableInsertRow(table, bytes)
    if message != "" { return message }
    column: int = module.tables[table.index].auto_column
    if column < 0 { return "" }
    // the host answers with the generated number alone, little endian as the field is
    field: reflect.Struct_Field = reflect.struct_field_at(value.id, column)
    if len(generated) != field.type.size { return "the automatic increment field does not match the column" }
    mem.copy(rawptr(uintptr(row) + field.offset), raw_data(generated), len(generated))
    return ""
}

// Replaces the row with the same value in the unique index `columns` (usually the primary key) by `row`. "" or the text of the error.
TableUpdateOf :: proc(table: Table, columns: []int, row: ^$Row) -> string {
    bytes, fits := encodeRow(row^)
    if !fits { return "the row does not fit" }
    return TableUpdate(table, columns, bytes)
}
