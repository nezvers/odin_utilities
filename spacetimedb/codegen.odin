#+build !js
package spacetimedb

// Code generation from the schema of a database (`GET /v1/database/<name>/schema?version=9`, see `DatabaseSchema`, or a saved copy): an Odin file with a struct for every type of the module, the
// readers and writers of them (BSATN), one `Call<Reducer>` proc per reducer and per procedure (with `Read<Procedure>Result` for what it answers), the tables and views to keep in a `Cache`, and a
// `Find<Table>By<Columns>` for every primary key, unique column and index of a public table, like `spacetime generate` does for the other languages. The generated code
// uses this library for everything else, so what it contains is only what the module says.
//
//     source, ok := GenerateSource(schema_json, {package_name = "game_data", library = "../spacetimedb"}, context.allocator)
//
// Types: bool, the integers (128 and 256 bit ones are byte arrays, see wide.odin), f32, f64, string, Identity, ConnectionId, Timestamp, TimeDuration, `Maybe(T)` for an option, `[]T` for an array
// (made with the temp allocator when read: free it with the frame), a struct for a product, an enum for a sum of units and a union of `Type_Variant` structs for the other sums.
// Strings and bytes that are read point into the frame (or the cache) they came from.

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import "base:runtime"
import "core:os"
import "core:testing"
import pcap "../process_capture"

GenerateOptions :: struct {
    package_name: string,           // the package of the generated file
    library: string,                // the import path of this library, as written in the generated file ("../spacetimedb")
    call_buffer: int,               // bytes of the stack buffer of a reducer call (default 4096)
    schema_v10: string,             // the version 10 schema of the same database, only for the keys of its views ("": a changed row of a view arrives as a delete and an insert)
}

@(private)
Generator :: struct {
    types: json.Array,                          // the typespace
    names: []string,                            // the name of each typespace entry: "" until the `types` list names it
    out: strings.Builder,
    helpers: strings.Builder,                   // the readers and writers of arrays and options, once each
    emitted: map[string]bool,
    allocator: runtime.Allocator,
}

@(private)
jsonField :: proc(value: json.Value, key: string) -> (field: json.Value, ok: bool) {
    object, is_object := value.(json.Object)
    if !is_object { return nil, false }
    return object[key]
}

// A value of the schema JSON that is a tagged one (`{"Ref": 0}`, `{"String": []}`): the tag and what it holds
@(private)
jsonTag :: proc(value: json.Value) -> (tag: string, payload: json.Value, ok: bool) {
    object, is_object := value.(json.Object)
    if !is_object || len(object) != 1 { return "", nil, false }
    for key, item in object { return key, item, true }
    return "", nil, false
}

// `{"some": x}` or `{"none": []}` of the schema JSON
@(private)
jsonSome :: proc(value: json.Value) -> (inner: json.Value, ok: bool) {
    return jsonField(value, "some")
}

@(private)
jsonInt :: proc(value: json.Value) -> int {
    #partial switch v in value {
    case json.Integer: return int(v)
    case json.Float: return int(v)
    }
    return 0
}

@(private)
jsonStr :: proc(value: json.Value) -> string {
    text, _ := value.(json.String)
    return text
}

@(private)
KEYWORDS :: [?]string{"asm", "auto_cast", "bit_field", "bit_set", "break", "case", "cast", "context", "continue", "defer", "distinct", "do", "dynamic", "else", "enum", "fallthrough", "for", "foreign", "if", "import", "in", "map", "matrix", "not_in", "or_break", "or_continue", "or_else", "or_return", "package", "proc", "return", "struct", "switch", "transmute", "typeid", "union", "using", "when", "where"}

@(private)
identifier :: proc(name: string, allocator: runtime.Allocator) -> string {
    keywords := KEYWORDS
    for keyword in keywords {
        if name == keyword { return strings.concatenate({name, "_"}, allocator) }
    }
    return name
}

@(private)
pascal :: proc(name: string, allocator: runtime.Allocator) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, allocator)
    upper: bool = true
    for r in name {
        if r == '_' || r == ' ' || r == '-' {
            upper = true
            continue
        }
        if upper && r >= 'a' && r <= 'z' { strings.write_rune(&builder, r - 32) } else { strings.write_rune(&builder, r) }
        upper = false
    }
    return strings.to_string(builder)
}

@(private)
primitiveType :: proc(tag: string) -> (odin: string, read: string, write: string, ok: bool) {
    switch tag {
    case "Bool": return "bool", "st.ReadBool", "st.WriteBool", true
    case "I8": return "i8", "st.ReadI8", "st.WriteI8", true
    case "U8": return "u8", "st.ReadU8", "st.WriteU8", true
    case "I16": return "i16", "st.ReadI16", "st.WriteI16", true
    case "U16": return "u16", "st.ReadU16", "st.WriteU16", true
    case "I32": return "i32", "st.ReadI32", "st.WriteI32", true
    case "U32": return "u32", "st.ReadU32", "st.WriteU32", true
    case "I64": return "i64", "st.ReadI64", "st.WriteI64", true
    case "U64": return "u64", "st.ReadU64", "st.WriteU64", true
    case "I128", "U128": return "[16]u8", "st.ReadWide16", "st.WriteWide16", true
    case "I256", "U256": return "[32]u8", "st.ReadWide32", "st.WriteWide32", true
    case "F32": return "f32", "st.ReadF32", "st.WriteF32", true
    case "F64": return "f64", "st.ReadF64", "st.WriteF64", true
    case "String": return "string", "st.ReadString", "st.WriteString", true
    }
    return "", "", "", false
}

// The types that the server defines for itself: an Identity is a product of one u256 named `__identity__`, a ScheduleAt a sum of Interval and Time. They are written inline in a column
// by a module that makes its own description, and as a reference to a named type by others: `specialInline` looks at the type itself, `specialType` at an entry of the typespace.
@(private)
specialInline :: proc(t: json.Value) -> (odin: string, read: string, write: string, ok: bool) {
    tag, payload, tagged := jsonTag(t)
    if !tagged { return }
    if tag == "Sum" {
        variants, _ := jsonField(payload, "variants")
        list, is_list := variants.(json.Array)
        if !is_list || len(list) != 2 { return }
        first, _ := jsonSome(jsonField(list[0], "name") or_else nil)
        second, _ := jsonSome(jsonField(list[1], "name") or_else nil)
        if jsonStr(first) == "Interval" && jsonStr(second) == "Time" { return "st.ScheduleAt", "st.ReadScheduleAt", "st.WriteScheduleAt", true }
        return
    }
    if tag != "Product" { return }
    elements, _ := jsonField(payload, "elements")
    list, is_list := elements.(json.Array)
    if !is_list || len(list) != 1 { return }
    name, _ := jsonSome(jsonField(list[0], "name") or_else nil)
    switch jsonStr(name) {
    case "__identity__": return "st.Identity", "st.ReadIdentity", "st.WriteIdentity", true
    case "__connection_id__": return "st.ConnectionId", "st.ReadConnectionId", "st.WriteConnectionId", true
    case "__timestamp_micros_since_unix_epoch__": return "st.Timestamp", "readTimestamp", "writeTimestamp", true
    case "__time_duration_micros__": return "st.TimeDuration", "readTimeDuration", "writeTimeDuration", true
    }
    return
}

@(private)
specialType :: proc(g: ^Generator, index: int) -> (odin: string, read: string, write: string, ok: bool) {
    if index < 0 || index >= len(g.types) { return }
    return specialInline(g.types[index])
}

@(private)
isOption :: proc(payload: json.Value) -> (inner: json.Value, ok: bool) {
    variants, _ := jsonField(payload, "variants")
    list, is_list := variants.(json.Array)
    if !is_list || len(list) != 2 { return nil, false }
    first, _ := jsonSome(jsonField(list[0], "name") or_else nil)
    second, _ := jsonSome(jsonField(list[1], "name") or_else nil)
    if jsonStr(first) == "some" && jsonStr(second) == "none" { return jsonField(list[0], "algebraic_type") }
    if jsonStr(first) == "none" && jsonStr(second) == "some" { return jsonField(list[1], "algebraic_type") }
    return nil, false
}

// Is this the product with no elements (a unit): the payload of a variant that carries nothing
@(private)
isUnit :: proc(value: json.Value) -> bool {
    tag, payload, ok := jsonTag(value)
    if !ok || tag != "Product" { return false }
    elements, _ := jsonField(payload, "elements")
    list, is_list := elements.(json.Array)
    return is_list && len(list) == 0
}

@(private)
typeName :: proc(g: ^Generator, index: int) -> string {
    if index >= 0 && index < len(g.names) && g.names[index] != "" { return g.names[index] }
    return fmt.aprintf("Type%d", index, allocator = g.allocator)
}

// The name used to build the names of the helpers of one type (`Array_U32`, `Option_Person`)
@(private)
mangle :: proc(g: ^Generator, t: json.Value) -> string {
    tag, payload, _ := jsonTag(t)
    if odin, _, _, special := specialInline(t); special { return strings.trim_prefix(odin, "st.") }
    switch tag {
    case "Ref":
        index: int = jsonInt(payload)
        if odin, _, _, special := specialType(g, index); special { return strings.trim_prefix(odin, "st.") }
        return typeName(g, index)
    case "Array": return strings.concatenate({"Array_", mangle(g, payload)}, g.allocator)
    case "Sum":
        if inner, ok := isOption(payload); ok { return strings.concatenate({"Option_", mangle(g, inner)}, g.allocator) }
        return "Sum"
    }
    return tag
}

@(private)
odinType :: proc(g: ^Generator, t: json.Value) -> string {
    tag, payload, _ := jsonTag(t)
    if odin, _, _, ok := primitiveType(tag); ok { return odin }
    if odin, _, _, special := specialInline(t); special { return odin }
    switch tag {
    case "Ref":
        index: int = jsonInt(payload)
        if odin, _, _, special := specialType(g, index); special { return odin }
        return typeName(g, index)
    case "Array": return strings.concatenate({"[]", odinType(g, payload)}, g.allocator)
    case "Sum":
        if inner, ok := isOption(payload); ok { return strings.concatenate({"Maybe(", odinType(g, inner), ")"}, g.allocator) }
    }
    return "struct {}"
}

// The reader (`proc(reader: ^st.Reader) -> T`) of a type; the ones of arrays and options are written once into `helpers`
@(private)
readProc :: proc(g: ^Generator, t: json.Value) -> string {
    tag, payload, _ := jsonTag(t)
    if _, read, _, ok := primitiveType(tag); ok { return read }
    if _, read, _, special := specialInline(t); special { return read }
    switch tag {
    case "Ref":
        index: int = jsonInt(payload)
        if _, read, _, special := specialType(g, index); special { return read }
        return strings.concatenate({typeName(g, index), "Read"}, g.allocator)
    case "Array":
        name: string = strings.concatenate({"Read_", mangle(g, t)}, g.allocator)
        if !g.emitted[name] {
            g.emitted[name] = true
            inner: string = readProc(g, payload)
            fmt.sbprintfln(&g.helpers, "%s :: proc(reader: ^st.Reader) -> %s {{", name, odinType(g, t))
            fmt.sbprintln(&g.helpers, "    count: int = st.ReadLength(reader, 1)")
            fmt.sbprintfln(&g.helpers, "    values: %s = make(%s, count, context.temp_allocator)", odinType(g, t), odinType(g, t))
            fmt.sbprintfln(&g.helpers, "    for i in 0 ..< count {{ values[i] = %s(reader) }}", inner)
            fmt.sbprintln(&g.helpers, "    return values\n}\n")
        }
        return name
    case "Sum":
        if inner_type, ok := isOption(payload); ok {
            name: string = strings.concatenate({"Read_", mangle(g, t)}, g.allocator)
            if !g.emitted[name] {
                g.emitted[name] = true
                inner: string = readProc(g, inner_type)
                fmt.sbprintfln(&g.helpers, "%s :: proc(reader: ^st.Reader) -> %s {{", name, odinType(g, t))
                fmt.sbprintfln(&g.helpers, "    if st.ReadTag(reader) == 0 {{ return %s(reader) }}", inner)
                fmt.sbprintln(&g.helpers, "    return nil\n}\n")
            }
            return name
        }
    }
    return "st.ReadU8"
}

@(private)
writeProc :: proc(g: ^Generator, t: json.Value) -> string {
    tag, payload, _ := jsonTag(t)
    if _, _, write, ok := primitiveType(tag); ok { return write }
    if _, _, write, special := specialInline(t); special { return write }
    switch tag {
    case "Ref":
        index: int = jsonInt(payload)
        if _, _, write, special := specialType(g, index); special { return write }
        return strings.concatenate({typeName(g, index), "Write"}, g.allocator)
    case "Array":
        name: string = strings.concatenate({"Write_", mangle(g, t)}, g.allocator)
        if !g.emitted[name] {
            g.emitted[name] = true
            inner: string = writeProc(g, payload)
            fmt.sbprintfln(&g.helpers, "%s :: proc(writer: ^st.Writer, values: %s) {{", name, odinType(g, t))
            fmt.sbprintln(&g.helpers, "    st.WriteLength(writer, len(values))")
            fmt.sbprintfln(&g.helpers, "    for value in values {{ %s(writer, value) }}", inner)
            fmt.sbprintln(&g.helpers, "}\n")
        }
        return name
    case "Sum":
        if inner_type, ok := isOption(payload); ok {
            name: string = strings.concatenate({"Write_", mangle(g, t)}, g.allocator)
            if !g.emitted[name] {
                g.emitted[name] = true
                inner: string = writeProc(g, inner_type)
                fmt.sbprintfln(&g.helpers, "%s :: proc(writer: ^st.Writer, value: %s) {{", name, odinType(g, t))
                fmt.sbprintfln(&g.helpers, "    if inner, ok := value.?; ok {{\n        st.WriteTag(writer, 0)\n        %s(writer, inner)\n    }} else {{\n        st.WriteTag(writer, 1)\n    }}", inner)
                fmt.sbprintln(&g.helpers, "}\n")
            }
            return name
        }
    }
    return "st.WriteU8"
}

// The size in bytes of a type that is the same for every value (a primary key can be cut from the start of a row only then); 0 when it varies
@(private)
fixedSize :: proc(g: ^Generator, t: json.Value) -> int {
    tag, payload, _ := jsonTag(t)
    if odin, _, _, special := specialInline(t); special {
        switch odin {
        case "st.Identity": return 32
        case "st.ConnectionId": return 16
        case "st.Timestamp", "st.TimeDuration": return 8
        }
        return 0
    }
    switch tag {
    case "Bool", "I8", "U8": return 1
    case "I16", "U16": return 2
    case "I32", "U32", "F32": return 4
    case "I64", "U64", "F64": return 8
    case "I128", "U128": return 16
    case "I256", "U256": return 32
    case "Ref":
        index: int = jsonInt(payload)
        if index < 0 || index >= len(g.types) { return 0 }
        ref_tag, ref_payload, _ := jsonTag(g.types[index])
        if ref_tag != "Product" { return 0 }
        elements, _ := jsonField(ref_payload, "elements")
        total: int
        for element in elements.(json.Array) or_else nil {
            algebraic, _ := jsonField(element, "algebraic_type")
            size: int = fixedSize(g, algebraic)
            if size == 0 { return 0 }
            total += size
        }
        return total
    }
    return 0
}

@(private)
fieldName :: proc(g: ^Generator, element: json.Value, index: int) -> string {
    name, has := jsonSome(jsonField(element, "name") or_else nil)
    if has && jsonStr(name) != "" { return identifier(jsonStr(name), g.allocator) }
    return fmt.aprintf("field%d", index, allocator = g.allocator)
}

@(private)
emitType :: proc(g: ^Generator, index: int) {
    if _, _, _, special := specialType(g, index); special { return }
    t: json.Value = g.types[index]
    tag, payload, _ := jsonTag(t)
    name: string = typeName(g, index)
    out: ^strings.Builder = &g.out
    switch tag {
    case "Product":
        elements, _ := jsonField(payload, "elements")
        list, _ := elements.(json.Array)
        fmt.sbprintfln(out, "%s :: struct {{", name)
        for element, i in list {
            algebraic, _ := jsonField(element, "algebraic_type")
            fmt.sbprintfln(out, "    %s: %s,", fieldName(g, element, i), odinType(g, algebraic))
        }
        fmt.sbprintln(out, "}\n")
        fmt.sbprintfln(out, "%sRead :: proc(reader: ^st.Reader) -> %s {{", name, name)
        fmt.sbprintfln(out, "    value: %s", name)
        for element, i in list {
            algebraic, _ := jsonField(element, "algebraic_type")
            fmt.sbprintfln(out, "    value.%s = %s(reader)", fieldName(g, element, i), readProc(g, algebraic))
        }
        fmt.sbprintln(out, "    return value\n}\n")
        fmt.sbprintfln(out, "%sWrite :: proc(writer: ^st.Writer, value: %s) {{", name, name)
        for element, i in list {
            algebraic, _ := jsonField(element, "algebraic_type")
            fmt.sbprintfln(out, "    %s(writer, value.%s)", writeProc(g, algebraic), fieldName(g, element, i))
        }
        fmt.sbprintln(out, "}\n")
    case "Sum":
        variants, _ := jsonField(payload, "variants")
        list, _ := variants.(json.Array)
        all_units: bool = true
        for variant in list {
            algebraic, _ := jsonField(variant, "algebraic_type")
            if !isUnit(algebraic) { all_units = false }
        }
        if all_units {
            fmt.sbprintfln(out, "%s :: enum u8 {{", name)
            for variant, i in list {
                variant_name, _ := jsonSome(jsonField(variant, "name") or_else nil)
                fmt.sbprintfln(out, "    %s,", pascal(jsonStr(variant_name), g.allocator) if jsonStr(variant_name) != "" else fmt.aprintf("Variant%d", i, allocator = g.allocator))
            }
            fmt.sbprintln(out, "}\n")
            fmt.sbprintfln(out, "%sRead :: proc(reader: ^st.Reader) -> %s {{\n    return %s(st.ReadTag(reader))\n}}\n", name, name, name)
            fmt.sbprintfln(out, "%sWrite :: proc(writer: ^st.Writer, value: %s) {{\n    st.WriteTag(writer, u8(value))\n}}\n", name, name)
        } else {
            names: [dynamic]string
            names.allocator = g.allocator
            for variant, i in list {
                variant_name, _ := jsonSome(jsonField(variant, "name") or_else nil)
                algebraic, _ := jsonField(variant, "algebraic_type")
                full: string = fmt.aprintf("%s_%s", name, pascal(jsonStr(variant_name), g.allocator) if jsonStr(variant_name) != "" else fmt.aprintf("Variant%d", i, allocator = g.allocator), allocator = g.allocator)
                append(&names, full)
                if isUnit(algebraic) { fmt.sbprintfln(out, "%s :: struct {{}}", full) } else { fmt.sbprintfln(out, "%s :: struct {{ value: %s }}", full, odinType(g, algebraic)) }
            }
            fmt.sbprintfln(out, "%s :: union {{", name)
            for full in names { fmt.sbprintfln(out, "    %s,", full) }
            fmt.sbprintln(out, "}\n")
            fmt.sbprintfln(out, "%sRead :: proc(reader: ^st.Reader) -> %s {{", name, name)
            fmt.sbprintln(out, "    switch st.ReadTag(reader) {")
            for variant, i in list {
                algebraic, _ := jsonField(variant, "algebraic_type")
                if isUnit(algebraic) { fmt.sbprintfln(out, "    case %d: return %s{{}}", i, names[i]) } else { fmt.sbprintfln(out, "    case %d: return %s{{value = %s(reader)}}", i, names[i], readProc(g, algebraic)) }
            }
            fmt.sbprintln(out, "    }\n    reader.failed = true\n    return nil\n}\n")
            fmt.sbprintfln(out, "%sWrite :: proc(writer: ^st.Writer, value: %s) {{", name, name)
            fmt.sbprintln(out, "    switch variant in value {")
            for variant, i in list {
                algebraic, _ := jsonField(variant, "algebraic_type")
                fmt.sbprintfln(out, "    case %s:", names[i])
                fmt.sbprintfln(out, "        st.WriteTag(writer, %d)", i)
                if !isUnit(algebraic) { fmt.sbprintfln(out, "        %s(writer, variant.value)", writeProc(g, algebraic)) }
            }
            fmt.sbprintln(out, "    }\n}\n")
        }
    case:
        // an alias of another type (an array or a primitive named by the module): the name is the type
        fmt.sbprintfln(out, "%s :: %s\n", name, odinType(g, t))
    }
}

// The source of a package for a schema (JSON as the server gives it). `ok` false when the JSON is not a schema. The text is made with `allocator`.
GenerateSource :: proc(schema_json: string, options: GenerateOptions, allocator: runtime.Allocator) -> (source: string, ok: bool) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena, context.temp_allocator, context.temp_allocator)
    scratch: runtime.Allocator = mem.dynamic_arena_allocator(&arena)
    defer mem.dynamic_arena_destroy(&arena)

    value, error := json.parse(transmute([]u8)schema_json, json.DEFAULT_SPECIFICATION, true, scratch)
    if error != .None { return "", false }
    typespace, has_typespace := jsonField(value, "typespace")
    types_value, _ := jsonField(typespace, "types")
    types, is_array := types_value.(json.Array)
    if !has_typespace || !is_array { return "", false }

    g: Generator = {types = types, allocator = scratch}
    g.names = make([]string, len(types), scratch)
    g.emitted = make(map[string]bool, scratch)
    strings.builder_init(&g.out, scratch)
    strings.builder_init(&g.helpers, scratch)
    named, _ := jsonField(value, "types")
    for entry in named.(json.Array) or_else nil {
        name, _ := jsonField(entry, "name")
        inner, _ := jsonField(name, "name")
        index: int = jsonInt(jsonField(entry, "ty") or_else nil)
        if index >= 0 && index < len(g.names) { g.names[index] = jsonStr(inner) }
    }

    package_name: string = options.package_name if options.package_name != "" else "spacetimedb_schema"
    library: string = options.library if options.library != "" else "../spacetimedb"
    buffer_size: int = options.call_buffer if options.call_buffer > 0 else 4096

    for _, index in types { emitType(&g, index) }

    // the tables and the views: their names, and the cache to keep them
    body: strings.Builder
    strings.builder_init(&body, scratch)
    exports_value, _ := jsonField(value, "misc_exports")
    exports: json.Array = exports_value.(json.Array) or_else nil
    kept: [dynamic]Kept
    kept.allocator = scratch
    tables_value, _ := jsonField(value, "tables")
    for table in tables_value.(json.Array) or_else nil {
        if jsonTableHidden(table) { continue }
        append(&kept, Kept{jsonStr(jsonField(table, "name") or_else nil), keySize(&g, table)})
    }
    // a view is subscribed to like a table; its rows have a key only when the module names one (the version 9 schema does not say, the version 10 one does)
    view_keys: json.Array = viewKeys(options.schema_v10, scratch)
    for entry in exports {
        tag, view, _ := jsonTag(entry)
        if tag != "View" { continue }
        if public, _ := (jsonField(view, "is_public") or_else nil).(json.Boolean); !public { continue }
        name: string = jsonStr(jsonField(view, "name") or_else nil)
        append(&kept, Kept{name, viewKeySize(&g, view, name, view_keys)})
    }
    fmt.sbprintln(&body, "// The tables and views that clients can subscribe to, kept in a `st.Cache` by `TablesAdd`")
    fmt.sbprintln(&body, "Tables :: struct {")
    for table in kept { fmt.sbprintfln(&body, "    %s: int,", identifier(table.name, scratch)) }
    fmt.sbprintln(&body, "}\n")
    fmt.sbprintln(&body, "TablesAdd :: proc(cache: ^st.Cache) -> Tables {")
    fmt.sbprintln(&body, "    tables: Tables")
    for table in kept { fmt.sbprintfln(&body, "    tables.%s = st.CacheTableAdd(cache, \"%s\", %d)", identifier(table.name, scratch), table.name, table.key_size) }
    fmt.sbprintln(&body, "    return tables\n}\n")
    fmt.sbprintln(&body, "// Subscribes to every public table and view (`SELECT *` each); the cache then holds the whole database that this client may see")
    fmt.sbprintln(&body, "SubscribeAll :: proc(connection: ^st.Connection, query_set_id: u32) -> u32 {")
    fmt.sbprintf(&body, "    queries: [%d]string = {{", len(kept))
    for table, i in kept {
        if i > 0 { fmt.sbprint(&body, ", ") }
        fmt.sbprintf(&body, "\"SELECT * FROM %s\"", table.name)
    }
    fmt.sbprintln(&body, "}")
    fmt.sbprintln(&body, "    return st.ConnectionSubscribe(connection, query_set_id, queries[:])\n}\n")

    for table in tables_value.(json.Array) or_else nil {
        if !jsonTableHidden(table) { emitFinds(&g, &body, table) }
    }

    // the reducers
    reducers_value, _ := jsonField(value, "reducers")
    for reducer in reducers_value.(json.Array) or_else nil {
        if _, lifecycle := jsonSome(jsonField(reducer, "lifecycle") or_else nil); lifecycle { continue }
        emitCall(&g, &body, reducer, "st.ConnectionCallReducer", buffer_size)
    }

    // the procedures: called like a reducer, and they answer with a value
    for entry in exports {
        tag, procedure, _ := jsonTag(entry)
        if tag != "Procedure" { continue }
        emitCall(&g, &body, procedure, "st.ConnectionCallProcedure", buffer_size)
        emitResult(&g, &body, procedure)
    }

    result: strings.Builder
    strings.builder_init(&result, allocator)
    fmt.sbprintfln(&result, "package %s\n", package_name)
    fmt.sbprintln(&result, "// Generated by spacetimedb/tool/generate from the schema of a database. Do not edit: generate it again when the module changes.\n")
    fmt.sbprintfln(&result, "import st \"%s\"\n", library)
    strings.write_string(&result, `// Timestamp and TimeDuration are i64 microseconds on the wire
readTimestamp :: proc(reader: ^st.Reader) -> st.Timestamp {
    return st.Timestamp(st.ReadI64(reader))
}

writeTimestamp :: proc(writer: ^st.Writer, value: st.Timestamp) {
    st.WriteI64(writer, i64(value))
}

readTimeDuration :: proc(reader: ^st.Reader) -> st.TimeDuration {
    return st.TimeDuration(st.ReadI64(reader))
}

writeTimeDuration :: proc(writer: ^st.Writer, value: st.TimeDuration) {
    st.WriteI64(writer, i64(value))
}

`)
    strings.write_string(&result, strings.to_string(g.out))
    strings.write_string(&result, strings.to_string(g.helpers))
    strings.write_string(&result, strings.to_string(body))
    return strings.to_string(result), true
}

// A table or a view that a client keeps
@(private)
Kept :: struct {
    name: string,
    key_size: int,
}

// `Call<Name>` of a reducer or a procedure: its arguments written one after the other
@(private)
emitCall :: proc(g: ^Generator, body: ^strings.Builder, function: json.Value, send: string, buffer_size: int) {
    name: string = jsonStr(jsonField(function, "name") or_else nil)
    params, _ := jsonField(function, "params")
    elements, _ := jsonField(params, "elements")
    list: json.Array = elements.(json.Array) or_else nil
    fmt.sbprintf(body, "Call%s :: proc(connection: ^st.Connection", pascal(name, g.allocator))
    for element, i in list {
        algebraic, _ := jsonField(element, "algebraic_type")
        fmt.sbprintf(body, ", %s: %s", fieldName(g, element, i), odinType(g, algebraic))
    }
    fmt.sbprintln(body, ") -> u32 {")
    // no buffer when there is nothing to write: `-vet` refuses a writer that only passes through
    if len(list) == 0 {
        fmt.sbprintfln(body, "    return %s(connection, \"%s\", nil)\n}}\n", send, name)
        return
    }
    fmt.sbprintfln(body, "    buffer: [%d]u8", buffer_size)
    fmt.sbprintln(body, "    writer: st.Writer = st.WriterMake(buffer[:])")
    for element, i in list {
        algebraic, _ := jsonField(element, "algebraic_type")
        fmt.sbprintfln(body, "    %s(&writer, %s)", writeProc(g, algebraic), fieldName(g, element, i))
    }
    fmt.sbprintfln(body, "    return %s(connection, \"%s\", st.WriterBytes(&writer))\n}}\n", send, name)
}

// Can the generator write a reader of this type? (a sum that is no option has a type only when the module names it)
@(private)
canRead :: proc(g: ^Generator, t: json.Value) -> bool {
    tag, payload, _ := jsonTag(t)
    if _, _, _, ok := primitiveType(tag); ok { return true }
    if _, _, _, special := specialInline(t); special { return true }
    switch tag {
    case "Ref": return true
    case "Array": return canRead(g, payload)
    case "Sum":
        if inner, ok := isOption(payload); ok { return canRead(g, inner) }
    }
    return false
}

// `Read<Procedure>Result`: the value that the answer of a procedure holds. Nothing for one that returns nothing.
@(private)
emitResult :: proc(g: ^Generator, body: ^strings.Builder, procedure: json.Value) {
    name: string = jsonStr(jsonField(procedure, "name") or_else nil)
    returns, _ := jsonField(procedure, "return_type")
    if isUnit(returns) { return }
    if !canRead(g, returns) {
        fmt.sbprintfln(body, "// `%s` returns a type without a name in the schema: read `result.value` (BSATN) by hand\n", name)
        return
    }
    fmt.sbprintfln(body, "// What `%s` answered: `ok` false when it failed (`result.message` says why) or the bytes are not this type", name)
    fmt.sbprintfln(body, "Read%sResult :: proc(result: st.ProcedureResult) -> (value: %s, ok: bool) {{", pascal(name, g.allocator), odinType(g, returns))
    fmt.sbprintln(body, "    if !result.returned { return }")
    fmt.sbprintln(body, "    reader: st.Reader = st.ReaderMake(result.value)")
    fmt.sbprintfln(body, "    value = %s(&reader)", readProc(g, returns))
    fmt.sbprintln(body, "    return value, !st.ReaderFailed(&reader) && st.ReaderLeft(&reader) == 0\n}\n")
}

// The columns of an index, a unique constraint or a primary key: a list of positions (a direct index names a single one)
@(private)
jsonColumns :: proc(value: json.Value, allocator: runtime.Allocator) -> []int {
    list, is_list := value.(json.Array)
    if !is_list {
        columns: []int = make([]int, 1, allocator)
        columns[0] = jsonInt(value)
        return columns
    }
    columns: []int = make([]int, len(list), allocator)
    for column, i in list { columns[i] = jsonInt(column) }
    return columns
}

// Is every one of `part` in `whole`
@(private)
columnsWithin :: proc(part, whole: []int) -> bool {
    outer: for column in part {
        for other in whole {
            if column == other { continue outer }
        }
        return false
    }
    return len(part) > 0
}

// Can two values of the type be compared with `!=` (what an index of the server can hold: integers, strings, bools, identities, times and enums)
@(private)
canCompare :: proc(g: ^Generator, t: json.Value) -> bool {
    tag, payload, _ := jsonTag(t)
    if _, _, _, ok := primitiveType(tag); ok { return true }
    if odin, _, _, special := specialInline(t); special { return odin != "st.ScheduleAt" }
    if tag != "Ref" { return false }
    index: int = jsonInt(payload)
    if odin, _, _, special := specialType(g, index); special { return odin != "st.ScheduleAt" }
    if index < 0 || index >= len(g.types) { return false }
    ref_tag, ref_payload, _ := jsonTag(g.types[index])
    if ref_tag != "Sum" { return false }
    variants, _ := jsonField(ref_payload, "variants")
    for variant in variants.(json.Array) or_else nil {
        algebraic, _ := jsonField(variant, "algebraic_type")
        if !isUnit(algebraic) { return false }
    }
    return true
}

// A parameter named after a column must not hide what the body of a lookup uses
@(private)
parameterName :: proc(g: ^Generator, element: json.Value, index: int) -> string {
    name: string = fieldName(g, element, index)
    switch name {
    case "cache", "tables", "out", "row", "found", "stored", "reader", "writer", "buffer", "it", "count", "st":
        return strings.concatenate({name, "_"}, g.allocator)
    }
    return name
}

// The lookups of a table: one for the primary key, every unique column and every index
@(private)
emitFinds :: proc(g: ^Generator, body: ^strings.Builder, table: json.Value) {
    index: int = jsonInt(jsonField(table, "product_type_ref") or_else nil)
    if index < 0 || index >= len(g.types) { return }
    _, payload, _ := jsonTag(g.types[index])
    elements_value, _ := jsonField(payload, "elements")
    elements: json.Array = elements_value.(json.Array) or_else nil

    unique, sets: [dynamic][]int
    unique.allocator, sets.allocator = g.allocator, g.allocator
    key: []int = jsonColumns(jsonField(table, "primary_key") or_else nil, g.allocator)
    if len(key) > 0 {
        append(&unique, key)
        append(&sets, key)
    }
    constraints, _ := jsonField(table, "constraints")
    for constraint in constraints.(json.Array) or_else nil {
        tag, data, _ := jsonTag(jsonField(constraint, "data") or_else nil)
        if tag != "Unique" { continue }
        columns: []int = jsonColumns(jsonField(data, "columns") or_else nil, g.allocator)
        append(&unique, columns)
        append(&sets, columns)
    }
    indexes, _ := jsonField(table, "indexes")
    for entry in indexes.(json.Array) or_else nil {
        _, columns, tagged := jsonTag(jsonField(entry, "algorithm") or_else nil)
        if tagged { append(&sets, jsonColumns(columns, g.allocator)) }
    }

    emitted: map[string]bool = make(map[string]bool, g.allocator)
    for columns in sets {
        if len(columns) == 0 { continue }
        is_unique: bool
        for part in unique {
            if columnsWithin(part, columns) { is_unique = true }
        }
        emitFind(g, body, table, index, elements, columns, is_unique, &emitted)
    }
}

@(private)
emitFind :: proc(g: ^Generator, body: ^strings.Builder, table: json.Value, type_index: int, elements: json.Array, columns: []int, is_unique: bool, emitted: ^map[string]bool) {
    table_name: string = jsonStr(jsonField(table, "name") or_else nil)
    name: strings.Builder
    described: strings.Builder
    parameters: strings.Builder
    strings.builder_init(&name, g.allocator)
    strings.builder_init(&described, g.allocator)
    strings.builder_init(&parameters, g.allocator)
    fmt.sbprintf(&name, "Find%sBy", pascal(table_name, g.allocator))
    last: int
    for column, i in columns {
        if column < 0 || column >= len(elements) { return }
        algebraic, _ := jsonField(elements[column], "algebraic_type")
        if !canCompare(g, algebraic) { return }
        column_name: string = fieldName(g, elements[column], column)
        if i > 0 {
            strings.write_string(&name, "And")
            strings.write_string(&described, " and ")
        }
        strings.write_string(&name, pascal(column_name, g.allocator))
        fmt.sbprintf(&described, "`%s`", column_name)
        fmt.sbprintf(&parameters, ", %s: %s", parameterName(g, elements[column], column), odinType(g, algebraic))
        last = max(last, column)
    }
    proc_name: string = strings.to_string(name)
    if emitted[proc_name] { return }
    emitted[proc_name] = true

    row: string = typeName(g, type_index)
    field: string = identifier(table_name, g.allocator)
    if is_unique {
        fmt.sbprintfln(body, "// The row of `%s` with this %s in the cache; its strings point into the cache", table_name, strings.to_string(described))
        fmt.sbprintfln(body, "%s :: proc(cache: ^st.Cache, tables: Tables%s) -> (row: %s, found: bool) {{", proc_name, strings.to_string(parameters), row)
    } else {
        fmt.sbprintfln(body, "// The rows of `%s` with this %s in the cache, as many as `out` holds; their strings point into the cache", table_name, strings.to_string(described))
        fmt.sbprintfln(body, "%s :: proc(cache: ^st.Cache, tables: Tables%s, out: []%s) -> []%s {{", proc_name, strings.to_string(parameters), row, row)
    }

    // the cache is indexed by the primary key when that is the start of the row: no other row is read then
    key: []int = jsonColumns(jsonField(table, "primary_key") or_else nil, g.allocator)
    key_size: int = keySize(g, table)
    if key_size > 0 && len(columns) == len(key) && columnsWithin(key, columns) {
        fmt.sbprintfln(body, "    buffer: [%d]u8", key_size)
        fmt.sbprintln(body, "    writer: st.Writer = st.WriterMake(buffer[:])")
        for column in key {
            algebraic, _ := jsonField(elements[column], "algebraic_type")
            fmt.sbprintfln(body, "    %s(&writer, %s)", writeProc(g, algebraic), parameterName(g, elements[column], column))
        }
        fmt.sbprintfln(body, "    stored: []u8 = st.CacheFind(cache, tables.%s, st.WriterBytes(&writer)) or_return", field)
        fmt.sbprintln(body, "    reader: st.Reader = st.ReaderMake(stored)")
        fmt.sbprintfln(body, "    return %sRead(&reader), true\n}}\n", row)
        return
    }

    // every row of the table is read up to the last column of the index, and whole only when it matches
    if !is_unique { fmt.sbprintln(body, "    count: int") }
    fmt.sbprintfln(body, "    it: st.CacheIterator = {{table = tables.%s}}", field)
    fmt.sbprintln(body, "    for stored in st.CacheNext(cache, &it) {")
    if !is_unique { fmt.sbprintln(body, "        if count >= len(out) { break }") }
    fmt.sbprintln(body, "        reader: st.Reader = st.ReaderMake(stored)")
    for position in 0 ..= last {
        algebraic, _ := jsonField(elements[position], "algebraic_type")
        wanted: bool
        for column in columns {
            if column == position { wanted = true }
        }
        if wanted {
            fmt.sbprintfln(body, "        if %s(&reader) != %s {{ continue }}", readProc(g, algebraic), parameterName(g, elements[position], position))
        } else {
            fmt.sbprintfln(body, "        _ = %s(&reader)", readProc(g, algebraic))
        }
    }
    fmt.sbprintln(body, "        reader = st.ReaderMake(stored)")
    if is_unique {
        fmt.sbprintfln(body, "        return %sRead(&reader), true", row)
        fmt.sbprintln(body, "    }\n    return\n}\n")
    } else {
        fmt.sbprintfln(body, "        out[count] = %sRead(&reader)", row)
        fmt.sbprintln(body, "        count += 1")
        fmt.sbprintln(body, "    }\n    return out[:count]\n}\n")
    }
}

@(private)
jsonTableHidden :: proc(table: json.Value) -> bool {
    access, _ := jsonField(table, "table_access")
    tag, _, _ := jsonTag(access)
    return tag == "Private"
}

// The bytes of the primary key at the start of a row, when the key is the first columns and all of them have a fixed size (0: the whole row is the key)
@(private)
keySize :: proc(g: ^Generator, table: json.Value) -> int {
    key, _ := jsonField(table, "primary_key")
    columns: json.Array = key.(json.Array) or_else nil
    if len(columns) == 0 { return 0 }
    index: int = jsonInt(jsonField(table, "product_type_ref") or_else nil)
    if index < 0 || index >= len(g.types) { return 0 }
    _, payload, _ := jsonTag(g.types[index])
    elements, _ := jsonField(payload, "elements")
    list: json.Array = elements.(json.Array) or_else nil
    total: int
    for column, position in columns {
        if jsonInt(column) != position || position >= len(list) { return 0 }
        algebraic, _ := jsonField(list[position], "algebraic_type")
        size: int = fixedSize(g, algebraic)
        if size == 0 { return 0 }
        total += size
    }
    return total
}

// The `ViewPrimaryKeys` section of a version 10 schema: `{"view_source_name": "mine", "columns": ["id"]}` for each view that has one
@(private)
viewKeys :: proc(schema_v10: string, allocator: runtime.Allocator) -> json.Array {
    if schema_v10 == "" { return nil }
    value, error := json.parse(transmute([]u8)schema_v10, allocator = allocator)
    if error != nil { return nil }
    sections, _ := jsonField(value, "sections")
    for section in sections.(json.Array) or_else nil {
        if tag, keys, ok := jsonTag(section); ok && tag == "ViewPrimaryKeys" { return keys.(json.Array) or_else nil }
    }
    return nil
}

// The bytes of the key at the start of a view's row, as `keySize` for a table: 0 when there is none, it is not the first column or its size varies
@(private)
viewKeySize :: proc(g: ^Generator, view: json.Value, name: string, keys: json.Array) -> int {
    column: string
    for key in keys {
        if jsonStr(jsonField(key, "view_source_name") or_else nil) != name { continue }
        columns: json.Array = (jsonField(key, "columns") or_else nil).(json.Array) or_else nil
        if len(columns) == 1 { column = jsonStr(columns[0]) }
    }
    if column == "" { return 0 }
    returned, _ := jsonField(view, "return_type")
    tag, row, _ := jsonTag(returned)
    if tag != "Array" { return 0 }
    reference, referred, _ := jsonTag(row)
    index: int = jsonInt(referred)
    if reference != "Ref" || index < 0 || index >= len(g.types) { return 0 }
    _, payload, _ := jsonTag(g.types[index])
    elements: json.Array = (jsonField(payload, "elements") or_else nil).(json.Array) or_else nil
    if len(elements) == 0 { return 0 }
    first, _ := jsonField(elements[0], "name")
    some, _ := jsonSome(first)
    if jsonStr(some) != column { return 0 }
    algebraic, _ := jsonField(elements[0], "algebraic_type")
    return fixedSize(g, algebraic)
}

// ============================================================ tests

// The generated files of fixtures/generated are the output of the generator for the two schemas of fixtures/: a change of the generator shows up as a difference here (generate them again
// with `odin run spacetimedb/tool/generate -- --schema ... --package ... --library ../../.. --out ...`), and they have to compile and work.

// tests run in the folder odin_utilities, so the fixtures are found from this file
@(private = "file")
FIXTURES :: #directory + "fixtures/"

@(private = "file")
normalize :: proc(text: string) -> string {
    plain, _ := strings.remove_all(text, "\r", context.temp_allocator)
    return strings.trim_space(plain)
}

@(private = "file")
checkGolden :: proc(t: ^testing.T, schema: string, package_name: string, golden: string) {
    schema_json, schema_error := os.read_entire_file(schema, context.temp_allocator)
    golden_text, golden_error := os.read_entire_file(golden, context.temp_allocator)
    if (schema_error != nil || golden_error != nil) && !os.exists(FIXTURES) {
        fmt.println("SKIPPED: the fixtures are files of the checkout")        // a phone runs the tests without the sources
        return
    }
    if schema_error != nil || golden_error != nil { testing.fail_now(t, "the fixture is missing") }
    source, ok := GenerateSource(string(schema_json), {package_name = package_name, library = "../../.."}, context.temp_allocator)
    testing.expect(t, ok)
    // the files may have been checked out with other line endings
    testing.expect(t, normalize(source) == normalize(string(golden_text)), "the generated file is not what the generator writes now")
}

@(test)
test_generator_output_is_the_committed_output :: proc(t: ^testing.T) {
    checkGolden(t, FIXTURES + "basic.schema.json", "basic", FIXTURES + "generated/basic/basic.odin")
    checkGolden(t, FIXTURES + "rich.schema.json", "rich", FIXTURES + "generated/rich/rich.odin")
    checkGolden(t, FIXTURES + "shapes.schema.json", "shapes", FIXTURES + "generated/shapes/shapes.odin")
}

@(test)
test_generator_rejects_what_is_not_a_schema :: proc(t: ^testing.T) {
    _, ok := GenerateSource("not json", {}, context.temp_allocator)
    testing.expect(t, !ok)
    _, empty := GenerateSource("{}", {}, context.temp_allocator)
    testing.expect(t, !empty)
}

// What the module of fixtures/shapes-rs does not have: a private view, and a procedure whose result the schema does not name
@(test)
test_generator_leaves_out_what_it_cannot_give :: proc(t: ^testing.T) {
    schema: string = `{"typespace": {"types": []}, "tables": [], "reducers": [], "misc_exports": [
        {"View": {"name": "hidden", "is_public": false, "return_type": {"Array": {"U32": []}}}},
        {"Procedure": {"name": "try_it", "params": {"elements": []}, "return_type": {"Sum": {"variants": [
            {"name": {"some": "ok"}, "algebraic_type": {"U32": []}}, {"name": {"some": "err"}, "algebraic_type": {"String": []}}]}}}},
        {"Procedure": {"name": "names", "params": {"elements": []}, "return_type": {"Array": {"String": []}}}}]}`
    source, ok := GenerateSource(schema, {}, context.temp_allocator)
    testing.expect(t, ok)
    testing.expect(t, !strings.contains(source, "hidden"), "a private view cannot be subscribed to")
    testing.expect(t, strings.contains(source, "CallTryIt ::"), "it can still be called")
    testing.expect(t, !strings.contains(source, "ReadTryItResult"), "no reader that would not compile")
    testing.expect(t, strings.contains(source, "ReadNamesResult :: proc(result: st.ProcedureResult) -> (value: []string, ok: bool)"))
}

// An index column named like something the lookup uses gets another name; a direct index names its column without a list
@(test)
test_generator_lookups_do_not_clash_with_their_columns :: proc(t: ^testing.T) {
    schema: string = `{"typespace": {"types": [{"Product": {"elements": [{"name": {"some": "count"}, "algebraic_type": {"U32": []}}]}}]},
        "types": [{"name": {"scope": [], "name": "Tally"}, "ty": 0}], "reducers": [],
        "tables": [{"name": "tally", "product_type_ref": 0, "primary_key": [], "constraints": [], "indexes": [{"algorithm": {"Direct": 0}}]}]}`
    source, ok := GenerateSource(schema, {}, context.temp_allocator)
    testing.expect(t, ok)
    testing.expect(t, strings.contains(source, "FindTallyByCount :: proc(cache: ^st.Cache, tables: Tables, count_: u32, out: []Tally) -> []Tally"))
}

@(test)
test_generated_packages_build_and_work :: proc(t: ^testing.T) {
    if !odinRuns() {
        fmt.println("SKIPPED: the odin compiler cannot be run here")
        return
    }
    check, _, check_errors, check_error := pcap.Exec({command = {"odin", "check", FIXTURES + "generated/basic", "-no-entry-point", "-strict-style", "-vet"}}, context.temp_allocator)
    testing.expectf(t, check_error == nil && check.exit_code == 0, "the generated basic package compiles: %s", string(check_errors))
    // the program is built in the temp folder under the process id: a fixed name in the checkout is shared by every agent that runs this test
    program: string = fmt.tprintf("%s/generated_rich_test_%d.exe", os.temp_dir(context.temp_allocator) or_else ".", os.get_pid())
    run, run_output, run_errors, run_error := pcap.Exec({command = {"odin", "test", FIXTURES + "generated/rich", "-strict-style", "-vet", fmt.tprintf("-out:%s", program)}}, context.temp_allocator)
    testing.expectf(t, run_error == nil && run.exit_code == 0, "the generated rich package passes its tests: %s %s", string(run_output), string(run_errors))
    os.remove(program)
    // only checked: its tests start a server, `tool/test` runs them as a package of their own (twice at once they would share a port)
    shapes, _, shapes_errors, shapes_error := pcap.Exec({command = {"odin", "check", FIXTURES + "generated/shapes", "-no-entry-point", "-strict-style", "-vet"}}, context.temp_allocator)
    testing.expectf(t, shapes_error == nil && shapes.exit_code == 0, "the generated shapes package compiles: %s", string(shapes_errors))
}
