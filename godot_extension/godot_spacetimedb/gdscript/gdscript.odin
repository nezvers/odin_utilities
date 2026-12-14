package gdscript

// A typed GDScript API for one database, from its schema (`GET /v1/database/<name>/schema?version=9`): a class for every type with its BSATN reader and writer, a static function for every
// reducer a client may call, and the rows of the tables and views by their name. With the classes of this library (`SpacetimeDBClient` or its Node):
//
//     const Db := preload("res://db.gd")
//     Db.subscribe_all(client)
//     Db.create_player(client, "Ada", 3, ["a"])                   # -> the request id, 0 when it could not be sent
//     var player = Db.decode_row(client.event_table(), client.event_row_bytes())      # a Db.PlayerData: player.name, player.level
//
// How the types arrive: integers as int (a u64 above the signed range wraps), 128 and 256 bit values and `Identity` as PackedByteArray, `Vec<u8>` as PackedByteArray, other vectors as Array,
// an option as the value or null, `Timestamp` and `TimeDuration` as int microseconds, an enum without values as int (`Db.TeamData.RED`), one with values as a class with `tag` and `value`.
// With the rows kept by the client (before subscribing):
//
//     Db.cache_all(client)                                        # updates then come as one UPDATE event (`row_updated`)
//     Db.get_rows(client, "player")                               # -> Array of Db.PlayerData
//     Db.find_player(client, 1)                                   # by the primary key; null when there is none
//
// Not generated: procedures (the client cannot call them yet).
//
// Names: a type `Team` is the class `TeamData` (so that no type hides a class of Godot), and a field, argument or reducer that GDScript or Object already uses gets a `_` behind it.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:testing"

Options :: struct {
    class_name: string,         // `class_name` of the script ("": none, `preload` it)
    schema_v10: string,         // the version 10 schema of the same database, only for the keys of its views
}

// Words that GDScript keeps for itself and the members of Object and RefCounted: a generated name must not be one of them
@(private)
TAKEN :: [?]string{
    "and", "as", "assert", "await", "break", "breakpoint", "class", "class_name", "const", "continue", "elif", "else", "enum", "extends", "false", "for", "func", "if", "in", "is", "match",
    "namespace", "not", "null", "or", "pass", "preload", "return", "self", "signal", "static", "super", "trait", "true", "var", "void", "when", "while", "yield", "PI", "TAU", "INF", "NAN",
    "script", "new", "get", "set", "call", "callv", "call_deferred", "connect", "disconnect", "free", "emit_signal", "tr", "tr_n", "notification", "to_string", "get_class", "is_class",
    "get_script", "set_script", "get_meta", "set_meta", "has_meta", "has_method", "has_signal", "reference", "unreference", "init_ref", "get_instance_id", "print", "str", "int", "float",
    "bool", "len", "range", "load",
}

@(private)
Generator :: struct {
    types: json.Array,          // the typespace
    names: []string,            // the class of each typespace entry
    out: strings.Builder,
    failed: string,             // the first thing of the schema that has no GDScript form
}

@(private)
field :: proc(value: json.Value, key: string) -> json.Value {
    object, is_object := value.(json.Object)
    if !is_object { return nil }
    return object[key]
}

@(private)
list :: proc(value: json.Value, key: string) -> json.Array {
    return field(value, key).(json.Array) or_else nil
}

// `{"Ref": 0}`, `{"String": []}`: the tag and what it holds
@(private)
tagged :: proc(value: json.Value) -> (tag: string, payload: json.Value) {
    object, is_object := value.(json.Object)
    if !is_object || len(object) != 1 { return "", nil }
    for key, item in object { return key, item }
    return "", nil
}

@(private)
text :: proc(value: json.Value) -> string {
    string_value, _ := value.(json.String)
    return string_value
}

// `{"some": "id"}`
@(private)
named :: proc(value: json.Value) -> string {
    return text(field(field(value, "name"), "some"))
}

@(private)
number :: proc(value: json.Value) -> int {
    #partial switch v in value {
    case json.Integer: return int(v)
    case json.Float: return int(v)
    }
    return 0
}

@(private)
safe :: proc(name: string) -> string {
    taken := TAKEN
    for word in taken {
        if name == word { return fmt.tprintf("%s_", name) }
    }
    return name
}

@(private)
constant :: proc(name: string) -> string {
    return safe(strings.to_upper(name, context.temp_allocator))
}

// The types that the server defines for itself, by what they are made of: "identity", "connection", "micros" (a Timestamp or a TimeDuration), "schedule" or ""
@(private)
special :: proc(type: json.Value) -> string {
    tag, payload := tagged(type)
    switch tag {
    case "Product":
        elements: json.Array = list(payload, "elements")
        if len(elements) != 1 { return "" }
        switch named(elements[0]) {
        case "__identity__": return "identity"
        case "__connection_id__": return "connection"
        case "__timestamp_micros_since_unix_epoch__", "__time_duration_micros__": return "micros"
        }
    case "Sum":
        variants: json.Array = list(payload, "variants")
        if len(variants) == 2 && named(variants[0]) == "Interval" && named(variants[1]) == "Time" { return "schedule" }
    }
    return ""
}

// What a type is once references are followed: the type itself, and the typespace entry it is (-1: written in place)
@(private)
resolve :: proc(g: ^Generator, type: json.Value) -> (resolved: json.Value, entry: int) {
    tag, payload := tagged(type)
    if tag != "Ref" { return type, -1 }
    index: int = number(payload)
    if index < 0 || index >= len(g.types) { return nil, -1 }
    return g.types[index], index
}

@(private)
optionOf :: proc(payload: json.Value) -> (inner: json.Value, ok: bool) {
    variants: json.Array = list(payload, "variants")
    if len(variants) != 2 || named(variants[0]) != "some" || named(variants[1]) != "none" { return nil, false }
    return field(variants[0], "algebraic_type"), true
}

@(private)
carriesValues :: proc(payload: json.Value) -> bool {
    for variant in list(payload, "variants") {
        tag, inner := tagged(field(variant, "algebraic_type"))
        if tag != "Product" || len(list(inner, "elements")) > 0 { return true }
    }
    return false
}

@(private)
unsupported :: proc(g: ^Generator, what: string) -> string {
    if g.failed == "" { g.failed = what }
    return "null"
}

// The GDScript that reads a value of the type from the StreamPeerBuffer `buffer`
@(private)
reader :: proc(g: ^Generator, type: json.Value, buffer: string, depth: int = 0) -> string {
    if depth > 16 { return unsupported(g, "a type that is nested too deep") }
    resolved, entry := resolve(g, type)
    switch special(resolved) {
    case "identity": return fmt.tprintf("_Io.read_bytes(%s, 32)", buffer)
    case "connection": return fmt.tprintf("_Io.read_bytes(%s, 16)", buffer)
    case "micros": return fmt.tprintf("%s.get_64()", buffer)
    case "schedule": return fmt.tprintf("ScheduleAt.decode(%s)", buffer)
    }
    tag, payload := tagged(resolved)
    switch tag {
    case "Bool": return fmt.tprintf("(%s.get_u8() != 0)", buffer)
    case "I8": return fmt.tprintf("%s.get_8()", buffer)
    case "U8": return fmt.tprintf("%s.get_u8()", buffer)
    case "I16": return fmt.tprintf("%s.get_16()", buffer)
    case "U16": return fmt.tprintf("%s.get_u16()", buffer)
    case "I32": return fmt.tprintf("%s.get_32()", buffer)
    case "U32": return fmt.tprintf("%s.get_u32()", buffer)
    case "I64": return fmt.tprintf("%s.get_64()", buffer)
    case "U64": return fmt.tprintf("%s.get_u64()", buffer)
    case "F32": return fmt.tprintf("%s.get_float()", buffer)
    case "F64": return fmt.tprintf("%s.get_double()", buffer)
    case "String": return fmt.tprintf("%s.get_utf8_string()", buffer)
    case "I128", "U128": return fmt.tprintf("_Io.read_bytes(%s, 16)", buffer)
    case "I256", "U256": return fmt.tprintf("_Io.read_bytes(%s, 32)", buffer)
    case "Array":
        element, _ := resolve(g, payload)
        if element_tag, _ := tagged(element); element_tag == "U8" { return fmt.tprintf("_Io.read_bytes(%s, %s.get_u32())", buffer, buffer) }
        inner: string = fmt.tprintf("x%d", depth)
        return fmt.tprintf("_Io.read_array(%s, func(%s): return %s)", buffer, inner, reader(g, payload, inner, depth + 1))
    case "Product":
        if entry >= 0 { return fmt.tprintf("%s.decode(%s)", g.names[entry], buffer) }
        if len(list(payload, "elements")) == 0 { return "null" }
    case "Sum":
        if inner_type, is_option := optionOf(payload); is_option {
            inner: string = fmt.tprintf("x%d", depth)
            return fmt.tprintf("_Io.read_option(%s, func(%s): return %s)", buffer, inner, reader(g, inner_type, inner, depth + 1))
        }
        if entry >= 0 {
            if carriesValues(payload) { return fmt.tprintf("%s.decode(%s)", g.names[entry], buffer) }
            return fmt.tprintf("%s.get_u8()", buffer)
        }
    }
    return unsupported(g, fmt.tprintf("the type `%s` written in place", tag))
}

// The GDScript statement that writes `value` of the type into the StreamPeerBuffer `buffer`
@(private)
writer :: proc(g: ^Generator, type: json.Value, buffer, value: string, depth: int = 0) -> string {
    if depth > 16 { return unsupported(g, "a type that is nested too deep") }
    resolved, entry := resolve(g, type)
    switch special(resolved) {
    case "identity", "connection": return fmt.tprintf("%s.put_data(%s)", buffer, value)
    case "micros": return fmt.tprintf("%s.put_64(%s)", buffer, value)
    case "schedule": return fmt.tprintf("%s.encode(%s)", value, buffer)
    }
    tag, payload := tagged(resolved)
    switch tag {
    case "Bool": return fmt.tprintf("%s.put_u8(1 if %s else 0)", buffer, value)
    case "I8": return fmt.tprintf("%s.put_8(%s)", buffer, value)
    case "U8": return fmt.tprintf("%s.put_u8(%s)", buffer, value)
    case "I16": return fmt.tprintf("%s.put_16(%s)", buffer, value)
    case "U16": return fmt.tprintf("%s.put_u16(%s)", buffer, value)
    case "I32": return fmt.tprintf("%s.put_32(%s)", buffer, value)
    case "U32": return fmt.tprintf("%s.put_u32(%s)", buffer, value)
    case "I64": return fmt.tprintf("%s.put_64(%s)", buffer, value)
    case "U64": return fmt.tprintf("%s.put_u64(%s)", buffer, value)
    case "F32": return fmt.tprintf("%s.put_float(%s)", buffer, value)
    case "F64": return fmt.tprintf("%s.put_double(%s)", buffer, value)
    case "String": return fmt.tprintf("%s.put_utf8_string(%s)", buffer, value)
    case "I128", "U128", "I256", "U256": return fmt.tprintf("%s.put_data(%s)", buffer, value)
    case "Array":
        element, _ := resolve(g, payload)
        if element_tag, _ := tagged(element); element_tag == "U8" { return fmt.tprintf("_Io.write_bytes(%s, %s)", buffer, value) }
        inner, item: string = fmt.tprintf("x%d", depth), fmt.tprintf("e%d", depth)
        return fmt.tprintf("_Io.write_array(%s, %s, func(%s, %s): %s)", buffer, value, inner, item, writer(g, payload, inner, item, depth + 1))
    case "Product":
        if entry >= 0 { return fmt.tprintf("%s.encode(%s)", value, buffer) }
        if len(list(payload, "elements")) == 0 { return "pass" }
    case "Sum":
        if inner_type, is_option := optionOf(payload); is_option {
            inner, item: string = fmt.tprintf("x%d", depth), fmt.tprintf("e%d", depth)
            return fmt.tprintf("_Io.write_option(%s, %s, func(%s, %s): %s)", buffer, value, inner, item, writer(g, inner_type, inner, item, depth + 1))
        }
        if entry >= 0 {
            if carriesValues(payload) { return fmt.tprintf("%s.encode(%s)", value, buffer) }
            return fmt.tprintf("%s.put_u8(%s)", buffer, value)
        }
    }
    unsupported(g, fmt.tprintf("the type `%s` written in place", tag))
    return "pass"
}

// The declared type of a field or an argument, "" for one that may be null or anything
@(private)
declared :: proc(g: ^Generator, type: json.Value) -> string {
    resolved, entry := resolve(g, type)
    switch special(resolved) {
    case "identity", "connection": return "PackedByteArray"
    case "micros": return "int"
    case "schedule": return "ScheduleAt"
    }
    tag, payload := tagged(resolved)
    switch tag {
    case "Bool": return "bool"
    case "I8", "U8", "I16", "U16", "I32", "U32", "I64", "U64": return "int"
    case "F32", "F64": return "float"
    case "String": return "String"
    case "I128", "U128", "I256", "U256": return "PackedByteArray"
    case "Array":
        element, _ := resolve(g, payload)
        if element_tag, _ := tagged(element); element_tag == "U8" { return "PackedByteArray" }
        return "Array"
    case "Product": return g.names[entry] if entry >= 0 else ""
    case "Sum":
        if _, is_option := optionOf(payload); is_option { return "" }
        if entry >= 0 { return g.names[entry] if carriesValues(payload) else "int" }
    }
    return ""
}

// A class of a struct of the schema
@(private)
emitProduct :: proc(g: ^Generator, name: string, payload: json.Value) {
    out: ^strings.Builder = &g.out
    fmt.sbprintfln(out, "\n\nclass %s:", name)
    elements: json.Array = list(payload, "elements")
    for element, i in elements {
        member: string = fieldName(element, i)
        type: string = declared(g, field(element, "algebraic_type"))
        if type == "" { fmt.sbprintfln(out, "\tvar %s = null", member) } else { fmt.sbprintfln(out, "\tvar %s: %s", member, type) }
    }
    fmt.sbprintfln(out, "\n\tstatic func decode(buffer: StreamPeerBuffer) -> %s:", name)
    fmt.sbprintfln(out, "\t\tvar row := %s.new()", name)
    for element, i in elements { fmt.sbprintfln(out, "\t\trow.%s = %s", fieldName(element, i), reader(g, field(element, "algebraic_type"), "buffer")) }
    fmt.sbprintln(out, "\t\treturn row")
    fmt.sbprintfln(out, "\n\tstatic func from_bytes(bytes: PackedByteArray) -> %s:", name)
    fmt.sbprintln(out, "\t\tvar buffer := StreamPeerBuffer.new()\n\t\tbuffer.data_array = bytes\n\t\treturn decode(buffer)")
    fmt.sbprintln(out, "\n\tfunc encode(buffer: StreamPeerBuffer) -> void:")
    for element, i in elements { fmt.sbprintfln(out, "\t\t%s", writer(g, field(element, "algebraic_type"), "buffer", fieldName(element, i))) }
    if len(elements) == 0 { fmt.sbprintln(out, "\t\tpass") }
}

// The name of a field: the one in the schema, but not one that a class already has
@(private)
fieldName :: proc(element: json.Value, place: int) -> string {
    name: string = named(element)
    if name == "" { return fmt.tprintf("field_%d", place) }
    if name == "decode" || name == "encode" || name == "from_bytes" || name == "buffer" { return fmt.tprintf("%s_", name) }
    return safe(name)
}

// An enum without values is a GDScript enum; one with values a class with the number of the variant and what it carries
@(private)
emitSum :: proc(g: ^Generator, name: string, payload: json.Value) {
    out: ^strings.Builder = &g.out
    variants: json.Array = list(payload, "variants")
    if !carriesValues(payload) {
        fmt.sbprintf(out, "\n\nenum %s {{ ", name)
        for variant, i in variants { fmt.sbprintf(out, "%s%s", ", " if i > 0 else "", constant(named(variant))) }
        fmt.sbprintln(out, " }")
        return
    }
    fmt.sbprintfln(out, "\n\nclass %s:", name)
    for variant, i in variants { fmt.sbprintfln(out, "\tconst %s = %d", constant(named(variant)), i) }
    fmt.sbprintln(out, "\tvar tag: int\n\tvar value = null")
    fmt.sbprintfln(out, "\n\tstatic func of(which: int, carried = null) -> %s:", name)
    fmt.sbprintfln(out, "\t\tvar made := %s.new()\n\t\tmade.tag = which\n\t\tmade.value = carried\n\t\treturn made", name)
    fmt.sbprintfln(out, "\n\tstatic func decode(buffer: StreamPeerBuffer) -> %s:", name)
    fmt.sbprintfln(out, "\t\tvar read := %s.new()\n\t\tread.tag = buffer.get_u8()\n\t\tmatch read.tag:", name)
    for variant, i in variants { fmt.sbprintfln(out, "\t\t\t%d:\n\t\t\t\tread.value = %s", i, reader(g, field(variant, "algebraic_type"), "buffer")) }
    fmt.sbprintln(out, "\t\treturn read")
    fmt.sbprintln(out, "\n\tfunc encode(buffer: StreamPeerBuffer) -> void:\n\t\tbuffer.put_u8(tag)\n\t\tmatch tag:")
    for variant, i in variants { fmt.sbprintfln(out, "\t\t\t%d:\n\t\t\t\t%s", i, writer(g, field(variant, "algebraic_type"), "buffer", "value")) }
}

@(private)
HELPERS :: `

class _Io:
	static func read_bytes(buffer: StreamPeerBuffer, count: int) -> PackedByteArray:
		if count <= 0 or count > buffer.get_available_bytes():
			return PackedByteArray()
		return buffer.get_data(count)[1]

	static func write_bytes(buffer: StreamPeerBuffer, bytes: PackedByteArray) -> void:
		buffer.put_u32(bytes.size())
		if not bytes.is_empty():
			buffer.put_data(bytes)

	static func read_array(buffer: StreamPeerBuffer, read: Callable) -> Array:
		var items := []
		for _i in mini(buffer.get_u32(), buffer.get_available_bytes()):
			items.append(read.call(buffer))
		return items

	static func write_array(buffer: StreamPeerBuffer, items: Array, write: Callable) -> void:
		buffer.put_u32(items.size())
		for item in items:
			write.call(buffer, item)

	static func read_option(buffer: StreamPeerBuffer, read: Callable):
		if buffer.get_u8() != 0:
			return null
		return read.call(buffer)

	static func write_option(buffer: StreamPeerBuffer, item, write: Callable) -> void:
		if item == null:
			buffer.put_u8(1)
		else:
			buffer.put_u8(0)
			write.call(buffer, item)


# When a scheduled reducer runs: every ` + "`micros`" + `, or once at that time since the Unix epoch
class ScheduleAt:
	var is_interval: bool
	var micros: int

	static func decode(buffer: StreamPeerBuffer) -> ScheduleAt:
		var at := ScheduleAt.new()
		at.is_interval = buffer.get_u8() == 0
		at.micros = buffer.get_64()
		return at

	func encode(buffer: StreamPeerBuffer) -> void:
		buffer.put_u8(0 if is_interval else 1)
		buffer.put_64(micros)
`

// The bytes a value of the type takes, 0 when that varies: a key of the client cache is at the start of a row and has one size
@(private)
fixedSize :: proc(g: ^Generator, type: json.Value) -> int {
    resolved, _ := resolve(g, type)
    switch special(resolved) {
    case "identity": return 32
    case "connection": return 16
    case "micros": return 8
    }
    tag, payload := tagged(resolved)
    switch tag {
    case "Bool", "I8", "U8": return 1
    case "I16", "U16": return 2
    case "I32", "U32", "F32": return 4
    case "I64", "U64", "F64": return 8
    case "I128", "U128": return 16
    case "I256", "U256": return 32
    case "Sum":
        if _, is_option := optionOf(payload); !is_option && !carriesValues(payload) { return 1 }
    }
    return 0
}

// The key of the rows of a table or a view: the elements of its class and the bytes they take, when they are its first columns and have one size
@(private)
keyOf :: proc(g: ^Generator, entry: int, columns: []int) -> (key: []json.Value, size: int) {
    _, payload := tagged(g.types[entry])
    elements: json.Array = list(payload, "elements")
    if len(columns) == 0 || len(columns) > len(elements) { return nil, 0 }
    for column, place in columns {
        if column != place { return nil, 0 }
        bytes: int = fixedSize(g, field(elements[place], "algebraic_type"))
        if bytes == 0 { return nil, 0 }
        size += bytes
    }
    return elements[:len(columns)], size
}

// The column the version 10 schema names as the key of a view, "" when it names none
@(private)
viewKey :: proc(schema_v10: json.Value, view: string) -> string {
    for section in list(schema_v10, "sections") {
        tag, keys := tagged(section)
        if tag != "ViewPrimaryKeys" { continue }
        for key in keys.(json.Array) or_else nil {
            if text(field(key, "view_source_name")) != view { continue }
            if columns: json.Array = list(key, "columns"); len(columns) == 1 { return text(columns[0]) }
        }
    }
    return ""
}

// A table or a view a client may subscribe to
@(private)
Row :: struct {
    name: string,
    entry: int,                 // of the typespace: the type of its rows
    key: []json.Value,          // the elements that are its key, empty without one
    key_size: int,
}

// The row cache of the client: cache_all, get_rows and a find for every table with a key
@(private)
emitCache :: proc(g: ^Generator, rows: []Row) {
    out: ^strings.Builder = &g.out
    strings.write_string(out, "\n\nconst KEY_SIZES := {")
    for row, i in rows { fmt.sbprintf(out, "%s\"%s\": %d", ", " if i > 0 else "", row.name, row.key_size) }
    fmt.sbprintln(out, "}")
    fmt.sbprintln(out, "\n\n# The client keeps the rows of every table from now on: call it before subscribing\nstatic func cache_all(client) -> void:\n\tfor table in TABLES:\n\t\tclient.cache_table(table, KEY_SIZES[table])")
    fmt.sbprintln(out, "\n\n# The kept rows of a table or a view as their class\nstatic func get_rows(client, table: String) -> Array:\n\treturn client.get_rows(table).map(func(bytes): return decode_row(table, bytes))")
    for row in rows {
        if row.key_size == 0 { continue }
        fmt.sbprintf(out, "\n\nstatic func find_%s(client", row.name)
        for element, i in row.key {
            type: string = declared(g, field(element, "algebraic_type"))
            if type == "" { fmt.sbprintf(out, ", %s", fieldName(element, i)) } else { fmt.sbprintf(out, ", %s: %s", fieldName(element, i), type) }
        }
        fmt.sbprintfln(out, ") -> %s:\n\tvar buffer := StreamPeerBuffer.new()", g.names[row.entry])
        for element, i in row.key { fmt.sbprintfln(out, "\t%s", writer(g, field(element, "algebraic_type"), "buffer", fieldName(element, i))) }
        fmt.sbprintfln(out, "\tvar bytes: PackedByteArray = client.get_row(\"%s\", buffer.data_array)\n\treturn null if bytes.is_empty() else %s.from_bytes(bytes)", row.name, g.names[row.entry])
    }
}

@(private)
emitReducer :: proc(g: ^Generator, reducer: json.Value, rows: []Row) {
    out: ^strings.Builder = &g.out
    name: string = text(field(reducer, "name"))
    function: string = safe(name)
    // not the name of a function that the script has already
    if name == "decode_row" || name == "subscribe_all" || name == "cache_all" || name == "get_rows" { function = fmt.tprintf("%s_", name) }
    for row in rows {
        if row.key_size > 0 && name == fmt.tprintf("find_%s", row.name) { function = fmt.tprintf("%s_", name) }
    }
    params: json.Array = list(field(reducer, "params"), "elements")
    fmt.sbprintf(out, "\n\nstatic func %s(client", function)
    for param, i in params {
        type: string = declared(g, field(param, "algebraic_type"))
        argument: string = fieldName(param, i)
        if argument == "client" { argument = "client_" }
        if type == "" { fmt.sbprintf(out, ", %s", argument) } else { fmt.sbprintf(out, ", %s: %s", argument, type) }
    }
    fmt.sbprintln(out, ") -> int:")
    fmt.sbprintln(out, "\tvar buffer := StreamPeerBuffer.new()")
    for param, i in params {
        argument: string = fieldName(param, i)
        if argument == "client" { argument = "client_" }
        fmt.sbprintfln(out, "\t%s", writer(g, field(param, "algebraic_type"), "buffer", argument))
    }
    fmt.sbprintfln(out, "\treturn client.call_reducer_bytes(\"%s\", buffer.data_array)", name)
}

// The script of the schema. `problem` says why there is none.
Generate :: proc(schema_json: string, options: Options = {}, allocator := context.allocator) -> (source: string, problem: string) {
    value, error := json.parse(transmute([]u8)schema_json, allocator = context.temp_allocator, parse_integers = true)
    if error != nil { return "", "the schema is not JSON" }
    g: Generator
    g.types = list(field(value, "typespace"), "types")
    if len(g.types) == 0 && field(value, "tables") == nil { return "", "this is not the schema of a database (version 9)" }
    g.names = make([]string, len(g.types), context.temp_allocator)
    strings.builder_init(&g.out, allocator)
    for named_type in list(value, "types") {
        index: int = number(field(named_type, "ty"))
        if index >= 0 && index < len(g.names) { g.names[index] = fmt.tprintf("%sData", text(field(field(named_type, "name"), "name"))) }
    }
    for &name, i in g.names {
        if name == "" { name = fmt.tprintf("Type%dData", i) }
    }

    fmt.sbprintln(&g.out, "# Generated from the schema of a database by godot_spacetimedb/tool/generate: do not edit.\nextends RefCounted")
    if options.class_name != "" { fmt.sbprintfln(&g.out, "class_name %s", options.class_name) }
    strings.write_string(&g.out, HELPERS)

    for type, i in g.types {
        if special(type) != "" { continue }         // Identity and the like are GDScript values
        tag, payload := tagged(type)
        switch tag {
        case "Product": emitProduct(&g, g.names[i], payload)
        case "Sum":
            if _, is_option := optionOf(payload); !is_option { emitSum(&g, g.names[i], payload) }
        }
    }

    // the tables and the views a client may subscribe to, with the class of their rows and their keys
    keys_value: json.Value
    if options.schema_v10 != "" {
        parsed, parse_error := json.parse(transmute([]u8)options.schema_v10, allocator = context.temp_allocator, parse_integers = true)
        if parse_error != nil { return "", "the version 10 schema is not JSON" }
        keys_value = parsed
    }
    rows: [dynamic]Row
    rows.allocator = context.temp_allocator
    scheduled: [dynamic]string
    scheduled.allocator = context.temp_allocator
    for table in list(value, "tables") {
        if reducer_name := text(field(field(field(table, "schedule"), "some"), "reducer_name")); reducer_name != "" { append(&scheduled, reducer_name) }
        if access, _ := tagged(field(table, "table_access")); access == "Private" { continue }
        index: int = number(field(table, "product_type_ref"))
        if index < 0 || index >= len(g.names) { continue }
        row: Row = {name = text(field(table, "name")), entry = index}
        columns: [dynamic]int
        columns.allocator = context.temp_allocator
        for column in list(table, "primary_key") { append(&columns, number(column)) }
        row.key, row.key_size = keyOf(&g, index, columns[:])
        append(&rows, row)
    }
    for export in list(value, "misc_exports") {
        tag, view := tagged(export)
        if tag != "View" { continue }
        if public, _ := field(view, "is_public").(json.Boolean); !public { continue }
        returned, element := tagged(field(view, "return_type"))
        if returned != "Array" { continue }
        _, entry := resolve(&g, element)
        if entry < 0 { continue }
        row: Row = {name = text(field(view, "name")), entry = entry}
        if column := viewKey(keys_value, row.name); column != "" {
            _, payload := tagged(g.types[entry])
            elements: json.Array = list(payload, "elements")
            if len(elements) > 0 && named(elements[0]) == column { row.key, row.key_size = keyOf(&g, entry, {0}) }
        }
        append(&rows, row)
    }
    strings.write_string(&g.out, "\n\nconst TABLES: Array[String] = [")
    for row, i in rows { fmt.sbprintf(&g.out, "%s\"%s\"", ", " if i > 0 else "", row.name) }
    fmt.sbprintln(&g.out, "]")
    fmt.sbprintln(&g.out, "\n\n# The row of a table or a view as its class, from `event_row_bytes()`; null for a table that is not here\nstatic func decode_row(table: String, bytes: PackedByteArray):\n\tmatch table:")
    for row in rows { fmt.sbprintfln(&g.out, "\t\t\"%s\":\n\t\t\treturn %s.from_bytes(bytes)", row.name, g.names[row.entry]) }
    fmt.sbprintln(&g.out, "\treturn null")
    fmt.sbprintln(&g.out, "\n\nstatic func subscribe_all(client) -> void:\n\tfor table in TABLES:\n\t\tclient.subscribe(\"SELECT * FROM \" + table)")

    emitCache(&g, rows[:])

    for reducer in list(value, "reducers") {
        if field(field(reducer, "lifecycle"), "some") != nil { continue }      // the database calls these
        name: string = text(field(reducer, "name"))
        is_scheduled: bool
        for other in scheduled { is_scheduled ||= other == name }
        if !is_scheduled { emitReducer(&g, reducer, rows[:]) }
    }
    if g.failed != "" { return "", fmt.aprintf("no GDScript form for %s", g.failed, allocator = allocator) }
    return strings.to_string(g.out), ""
}

// ------------------------------------------------------------------------------------------------------------------------
// Tests (that the script runs in Godot: godot_test)

@(private = "file")
SCHEMA :: `{"typespace": {"types": [
    {"Product": {"elements": [{"name": {"some": "id"}, "algebraic_type": {"U64": []}}, {"name": {"some": "class"}, "algebraic_type": {"Array": {"String": []}}}, {"name": {"some": "team"}, "algebraic_type": {"Ref": 1}}]}},
    {"Sum": {"variants": [{"name": {"some": "red"}, "algebraic_type": {"Product": {"elements": []}}}, {"name": {"some": "green"}, "algebraic_type": {"Product": {"elements": []}}}]}}]},
    "types": [{"name": {"scope": [], "name": "Player"}, "ty": 0}, {"name": {"scope": [], "name": "Team"}, "ty": 1}],
    "tables": [{"name": "player", "product_type_ref": 0, "primary_key": [0], "table_access": {"Public": []}, "schedule": {"none": []}},
        {"name": "secret", "product_type_ref": 0, "table_access": {"Private": []}, "schedule": {"some": {"reducer_name": "tick"}}}],
    "reducers": [{"name": "get", "params": {"elements": [{"name": {"some": "team"}, "algebraic_type": {"Ref": 1}}]}, "lifecycle": {"none": []}},
        {"name": "tick", "params": {"elements": []}, "lifecycle": {"none": []}},
        {"name": "init", "params": {"elements": []}, "lifecycle": {"some": {"Init": []}}}],
    "misc_exports": []}`

@(test)
test_the_script_has_the_types_the_tables_and_the_reducers_of_a_client :: proc(t: ^testing.T) {
    source, problem := Generate(SCHEMA, {class_name = "Db"}, context.temp_allocator)
    testing.expect_value(t, problem, "")
    for wanted in ([]string{
        "class_name Db\n", "class PlayerData:\n\tvar id: int\n\tvar class_: Array\n\tvar team: int\n", "enum TeamData { RED, GREEN }",
        "row.class_ = _Io.read_array(buffer, func(x0): return x0.get_utf8_string())", "_Io.write_array(buffer, class_, func(x0, e0): x0.put_utf8_string(e0))",
        "const TABLES: Array[String] = [\"player\"]", "static func get_(client, team: int) -> int:", "const KEY_SIZES := {\"player\": 8}",
        "static func find_player(client, id: int) -> PlayerData:", "client.get_row(\"player\", buffer.data_array)", "client.call_reducer_bytes(\"get\", buffer.data_array)",
    }) {
        testing.expectf(t, strings.contains(source, wanted), "the script has %q:\n%s", wanted, source)
    }
    // what a client does not call: the reducer of a schedule and of a lifecycle; and a private table
    testing.expect(t, !strings.contains(source, "func tick") && !strings.contains(source, "func init") && !strings.contains(source, "secret"), source)
    _, not_json := Generate("nothing", allocator = context.temp_allocator)
    testing.expect(t, not_json != "")
}
