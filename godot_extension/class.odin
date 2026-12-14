package gdextension

// A GDExtension in a few lines: describe classes (a name, a parent, methods with their argument and result kinds, how an instance is made and freed) and hand them to `Entry` from the
// `entry_symbol` of the library. GDScript then calls the methods; they are Odin procedures on plain values (an int, a bool, a float, a String as UTF-8 bytes, a PackedByteArray as bytes, Vector2 and Vector3 as f64s).
//
//     @(export)
//     my_entry :: proc "c" (get: gdextension.GetProcAddress, library: gdextension.Library, initialization: ^gdextension.Initialization) -> u8 {
//         return gdextension.Entry(get, library, initialization, {&my_class})
//     }
//
//     my_class: gdextension.Class = {
//         name = "Counter", parent = "RefCounted",
//         create = proc() -> rawptr { return new(int) },
//         destroy = proc(instance: rawptr) { free(instance) },
//         methods = {
//             {"add", {.INT}, .INT, proc(instance: rawptr, a: []gdextension.Value) -> gdextension.Value {
//                 counter: ^int = cast(^int)instance
//                 counter^ += int(a[0].number)
//                 return {kind = .INT, number = i64(counter^)}
//             }},
//         },
//     }
//
// Godot calls a method in two ways: with Variants (untyped GDScript, `call_func`) and with the native types (typed code, `ptrcall_func`); both are made from the same row. Callbacks run
// with a default context whose temp allocator is freed after each call: a `Value.text` that a method returns has to live that long (a string of the instance, or temp memory).
//
// Signals: a class lists `signals` (a name and the kinds of the arguments); GDScript connects to them as to any signal (`obj.connected.connect(f)`). The class tells the engine with
// `Emit(object, "name", {values})`; it gets its `object` from `bind`, called once when the object is made (keep it in the instance). Emit runs the connected callables at once, on the
// calling thread, and the engine allows it from the thread of a method call (the main thread in GDScript).
//
// Virtual methods: `virtuals = {{"_process", proc(instance: rawptr, delta: f64) {...}}}` with a Node as `parent`: the engine calls them (a class that updates itself, no script that polls). A
// class can be made twice from one table of methods, once under RefCounted and once under Node (see `godot_spacetimedb/lobby.odin`).
//
// Objects and the engine: an OBJECT value is the engine's pointer, `Call(object, "Node", "get_child_count", 894402480, {})` calls an engine method (the hash is in extension_api.json). Properties: `properties = {{"total", .INT, "get", "set_total"}}` over methods of the class (see the template). Argument kinds: bool, Object (see Call), int, float, String, PackedByteArray, Vector2, Vector3, PackedInt64Array, PackedFloat64Array, PackedStringArray, Array and Dictionary (flat: their elements are bool, int, float or String; a Dictionary has String keys). Objects are not here yet (TODO.md). The structs follow `gdextension_interface.h` of Godot 4.4 and later; see interface.odin.

import "base:runtime"
import "core:fmt"

Library :: GdLibrary
Initialization :: GdInitialization
InitializationLevel :: GdInitializationLevel

ValueKind :: enum u8 {
    NONE,
    BOOL,
    INT,
    STRING,
    BYTES,                  // a PackedByteArray (the bytes are in `text`)
    FLOAT,                  // a float (`real[0]`, 64 bit)
    VECTOR2,                // `real[0..1]` (32 bit floats in the engine)
    VECTOR3,                // `real[0..2]`
    ARRAY,                  // `items`: bool, int, float and String elements (other elements come as NONE)
    OBJECT,                 // an Object of the engine (a Node, a Resource ...): `object`, nil for null
    PACKED_INTS,            // a PackedInt64Array: `ints`
    PACKED_FLOATS,          // a PackedFloat64Array: `floats`
    PACKED_STRINGS,         // a PackedStringArray: `items` (kind STRING each)
    DICTIONARY,             // `keys` (Strings) and `items`, same length: bool, int, float and String values
    PACKED_INT32S,          // a PackedInt32Array: `ints32`
    PACKED_FLOAT32S,        // a PackedFloat32Array: `floats32`
    PACKED_VECTOR2S,        // a PackedVector2Array: `floats32`, x and y of every element one after the other
    PACKED_VECTOR3S,        // a PackedVector3Array: `floats32`, x, y, z
    PACKED_COLORS,          // a PackedColorArray: `floats32`, r, g, b, a
    VECTOR2I,               // `real[0..1]` (32 bit integers in the engine)
    VECTOR3I,               // `real[0..2]`
    VECTOR4,                // `real[0..3]`
    VECTOR4I,               // `real[0..3]`
    RECT2,                  // `real`: x, y, width, height
    RECT2I,                 // `real`: x, y, width, height
    COLOR,                  // `real`: r, g, b, a (0 to 1)
    QUATERNION,             // `real`: x, y, z, w
    PLANE,                  // `real`: the normal x, y, z and d
    AABB,                   // `floats32`: position x, y, z, size x, y, z
    TRANSFORM2D,            // `floats32`: x axis, y axis, origin (two numbers each)
    BASIS,                  // `floats32`: three rows of three numbers
    TRANSFORM3D,            // `floats32`: the Basis (nine numbers), then the origin
    PROJECTION,             // `floats32`: four columns of four numbers
    STRING_NAME,            // a StringName: its text in `text`
    NODE_PATH,              // a NodePath: its text in `text`
    CALLABLE,               // a Callable (a lambda or a method of GDScript): `callable`, call it with `CallableCall`. Yours until the call from Godot returns (also one read out of an Array or a Variant): keep it with `CallableCopy`
    RID,                    // a handle of an engine server (a body of PhysicsServer2D, a canvas item ...): its 64 bits in `number`, 0 is the empty one
    SIGNAL,                 // a Signal of an object: `signal`, use it with `SignalConnect` and `SignalEmit`. Ownership as for CALLABLE (`SignalCopy` to keep)
    PACKED_VECTOR4S,        // a PackedVector4Array: `floats32`, x, y, z, w
    VARIANT,                // an argument or result of any type: the Value comes with the kind of what really arrived (BOOL, INT, ..., ARRAY with nested items, NONE for a nil or a type that has no kind)
}

// An argument or a result. A string is UTF-8 bytes in `text`; a bool is `number` 0 or 1.
Value :: struct {
    kind: ValueKind,
    number: i64,
    text: []u8,
    real: [4]f64,
    items: []Value,             // an ARRAY, or the values of a DICTIONARY
    element_class: cstring,     // ARRAY result or argument: a typed Array of OBJECTs of this class ("Settings"), nil for a plain Array
    keys: []Value,              // the keys of a DICTIONARY (kind STRING)
    object: rawptr,             // OBJECT: the engine's pointer; it stays the engine's, keep it only as long as the engine keeps the object
    callable: [2]u64,           // CALLABLE: the engine's Callable (16 bytes); a copy that the library destroys after the call that received it
    signal: [2]u64,             // SIGNAL: the engine's Signal (16 bytes), owned as `callable` is
    ints: []i64,                // PACKED_INTS
    floats: []f64,              // PACKED_FLOATS
    ints32: []i32,              // PACKED_INT32S
    floats32: []f32,            // PACKED_FLOAT32S, PACKED_VECTOR2S, PACKED_VECTOR3S, PACKED_COLORS, PACKED_VECTOR4S: the components of the elements one after the other (32 bit floats, as the engine has them)
}

// The results of a method, one line each: `ValueText` keeps the bytes of the string until the call ends (a string of the instance or temp memory)
ValueText :: proc "contextless" (text: string) -> Value {
    return {kind = .STRING, text = transmute([]u8)text}
}

ValueInt :: proc "contextless" (number: i64) -> Value {
    return {kind = .INT, number = number}
}

ValueFloat :: proc "contextless" (number: f64) -> Value {
    return {kind = .FLOAT, real = {number, 0, 0, 0}}
}

ValueVector2 :: proc "contextless" (x, y: f64) -> Value {
    return {kind = .VECTOR2, real = {x, y, 0, 0}}
}

ValueVector3 :: proc "contextless" (x, y, z: f64) -> Value {
    return {kind = .VECTOR3, real = {x, y, z, 0}}
}

ValueArray :: proc "contextless" (items: []Value) -> Value {
    return {kind = .ARRAY, items = items}
}

// A typed Array of objects of `class` ("Node") for an argument or a result: the elements are objects of the engine (the temp allocator holds the list until the end of the call)
// A Callable that outlives the call that brought it (a callback to call later): the copy holds a reference until `CallableRelease`.
CallableCopy :: proc(callable: [2]u64) -> [2]u64 {
    source: [2]u64 = callable
    copy: [2]u64
    arguments: [1]rawptr = {&source}
    gd.callable_copy(&copy, raw_data(arguments[:]))
    return copy
}

CallableRelease :: proc(callable: ^[2]u64) {
    gd.type_destroy[GdVariantType.CALLABLE](callable)
    callable^ = {}
}

// A Signal that outlives the call that brought it, until `SignalRelease`. The copy does not keep the object of the signal alive.
SignalCopy :: proc(signal: [2]u64) -> [2]u64 {
    source: [2]u64 = signal
    copy: [2]u64
    arguments: [1]rawptr = {&source}
    gd.signal_copy(&copy, raw_data(arguments[:]))
    return copy
}

SignalRelease :: proc(signal: ^[2]u64) {
    gd.type_destroy[GdVariantType.SIGNAL](signal)
    signal^ = {}
}

// `signal.connect(callable)`; false when the engine refused it (a freed object, a connection that is there already)
SignalConnect :: proc(signal, callable: [2]u64) -> bool {
    result, ok := signalCall(signal, "connect", {{kind = .CALLABLE, callable = callable}})
    return ok && result.number == 0
}

// `signal.emit(arguments...)`
SignalEmit :: proc(signal: [2]u64, arguments: []Value) -> bool {
    _, ok := signalCall(signal, "emit", arguments)
    return ok
}

@(private)
signalCall :: proc(signal: [2]u64, method: cstring, arguments: []Value) -> (result: Value, ok: bool) {
    source: [2]u64 = signal
    self: GdVariant
    gd.type_from[GdVariantType.SIGNAL](&self, &source)
    return variantCall(&self, method, arguments)
}

// Calls a Callable (`callable.call(arguments...)`); false when the engine refused the call (an invalid Callable, a freed object). The text of a result lives in the temp allocator.
CallableCall :: proc(callable: [2]u64, arguments: []Value) -> (result: Value, ok: bool) {
    source: [2]u64 = callable
    self: GdVariant
    gd.type_from[GdVariantType.CALLABLE](&self, &source)
    return variantCall(&self, "call", arguments)
}

// A method of the value in a Variant, which is destroyed. The text of a result lives in the temp allocator.
@(private)
variantCall :: proc(self: ^GdVariant, name: cstring, arguments: []Value) -> (result: Value, ok: bool) {
    assert(len(arguments) <= MAX_ARGUMENTS)
    variants: [MAX_ARGUMENTS]GdVariant
    pointers: [MAX_ARGUMENTS]^GdVariant
    for value, i in arguments {
        valueToVariant(&variants[i], value)
        pointers[i] = &variants[i]
    }
    method: GdStringName = stringName(name)
    answer: GdVariant
    error: GdCallError
    gd.variant_call(self, &method, raw_data(pointers[:]), GdInt(len(arguments)), &answer, &error)
    result = variantToValue(&answer, context.temp_allocator)
    gd.variant_destroy(&answer)
    for i in 0 ..< len(arguments) { gd.variant_destroy(&variants[i]) }
    gd.variant_destroy(self)
    gd.destroy_string_name(&method)
    return result, error.error == .OK
}

ValueObjects :: proc(objects: []rawptr, class: cstring) -> Value {
    items: []Value = make([]Value, len(objects), context.temp_allocator)
    for object, i in objects { items[i] = {kind = .OBJECT, object = object} }
    return {kind = .ARRAY, items = items, element_class = class}
}

ValueDictionary :: proc "contextless" (keys: []Value, items: []Value) -> Value {
    assert_contextless(len(keys) == len(items))
    return {kind = .DICTIONARY, keys = keys, items = items}
}

ValueObject :: proc "contextless" (object: rawptr) -> Value {
    return {kind = .OBJECT, object = object}
}

// An object that a class keeps between two calls (a Resource in a property): `ObjectKeep` takes a reference when it is a RefCounted, `ObjectRelease` gives it back and frees the object when it was the
// last one. Both do nothing for nil. A Node is not reference counted: the engine owns it, do not keep it past its life. The result of `reference` is what the engine says about success.
ObjectKeep :: proc(object: rawptr) {
    if object == nil { return }
    Call(object, "RefCounted", "reference", 2240911060, {})
}

ObjectRelease :: proc(object: rawptr) {
    if object == nil { return }
    freed, ok := Call(object, "RefCounted", "unreference", 2240911060, {})
    if ok && freed.number != 0 { gd.object_destroy(object) }
}

ValueBool :: proc "contextless" (flag: bool) -> Value {
    return {kind = .BOOL, number = 1 if flag else 0}
}

MAX_ARGUMENTS :: 6
ARGUMENT_TEXT :: 1 << 17        // the biggest String argument

Method :: struct {
    name: cstring,
    arguments: []ValueKind,
    result: ValueKind,
    call: proc(instance: rawptr, arguments: []Value) -> Value,
}

Signal :: struct {
    name: cstring,
    arguments: []ValueKind,
}

// A virtual method of the parent that the class overrides: `_ready`, `_enter_tree`, `_exit_tree` (no argument), `_process`, `_physics_process` (the delta in seconds). Only these five,
// the parent has to be a Node (or a class below it) for the engine to call them.
Virtual :: struct {
    name: cstring,
    call: proc(instance: rawptr, delta: f64),
}

// A property of the class (the inspector shows it, GDScript reads and writes it as `object.name`): its getter and setter are methods of the class, found by name (`getter` takes no argument and
// returns `kind`, `setter` takes one argument of `kind`). A property that is read only has no `setter`.
// How the inspector edits a property: `Class.hints` lists them by property name (so a property literal stays `{name, kind, getter, setter}`). `.ENUM` with "Off,Low,High" (the values count from 0) or "Off:0,Low:5,High:10" on an INT or a STRING gives a dropdown, `.RANGE` with
// "0,1,0.01" (minimum, maximum, step; "0,100,1,or_greater" and the other words of Godot) a slider, `.FILE` with "*.png" a file picker, `.MULTILINE_TEXT` a text box, `.FLAGS` a list of check boxes.
Property :: struct {
    name: cstring,
    kind: ValueKind,
    getter: cstring,
    setter: cstring,
}

Hint :: struct {
    property: cstring,      // the name of a property of the class
    hint: PropertyHint,
    text: cstring,          // the `hint_string` of Godot
}

// A section of the inspector: the properties registered after it (in the order of `Class.properties`) go under the header `name` until the next group; `before` is the property that starts it. The
// engine also cuts the prefix off the names it shows (`prefix = "mixer_"` shows `mixer_volume` as `Volume`). `sub` makes a subgroup of the current group; an empty `name` ends the group, for properties
// that follow without a section.
Group :: struct {
    before: cstring,
    name: cstring,
    prefix: cstring,
    sub: bool,
}

// An integer constant of the class, in the enum `enum_name` ("" for none): GDScript reads `Counter.Mode.HIGH` and `Counter.HIGH`, and a property with `.ENUM` and the same names shows them.
// `bitfield` marks the members of a flags enum (values 1, 2, 4, ...).
Constant :: struct {
    enum_name: cstring,
    name: cstring,
    value: i64,
    bitfield: bool,
}

// The values of Godot's PropertyHint (the ones that make sense for a property of an extension class)
PropertyHint :: enum u32 {
    NONE = 0,
    RANGE = 1,
    ENUM = 2,
    ENUM_SUGGESTION = 3,        // like ENUM, but any value can be typed
    EXP_EASING = 4,
    LINK = 5,
    FLAGS = 6,
    LAYERS_2D_RENDER = 7,
    LAYERS_2D_PHYSICS = 8,
    LAYERS_3D_RENDER = 10,
    LAYERS_3D_PHYSICS = 11,
    FILE = 13,
    DIR = 14,
    GLOBAL_FILE = 15,
    GLOBAL_DIR = 16,
    RESOURCE_TYPE = 17,         // the text is the class: "Texture2D"
    MULTILINE_TEXT = 18,
    ARRAY_TYPE = 31,            // an Array property of one class: the text is "24/17:Settings" (24: object, 17: resource) or the name of a builtin type
    EXPRESSION = 19,
    PLACEHOLDER_TEXT = 20,      // the text is what the empty field shows
    COLOR_NO_ALPHA = 21,
}

Class :: struct {
    name: cstring,
    parent: cstring,
    methods: []Method,
    signals: []Signal,
    properties: []Property,
    statics: []cstring,             // optional: names of methods that are static (`Counter.twice(2)` without an object): the instance they receive is nil
    constants: []Constant,          // optional: enums and integer constants
    groups: []Group,                // optional: sections of the inspector
    hints: []Hint,                  // optional: inspector hints of properties (enum, range, file, ...)
    virtuals: []Virtual,
    bind: proc(instance: rawptr, object: rawptr),   // optional: gets the engine object of a new instance, for `Emit`
    create: proc() -> rawptr,       // the instance that goes with a new object (what the methods receive)
    destroy: proc(instance: rawptr),
    // made by Register
    name_id, parent_id: GdStringName,
    method_names: []GdStringName,
    method_infos: []GdMethodInfo,
    signal_names: []GdStringName,
    property_names: []GdStringName,    // name, getter, setter of each property: three entries
    property_hints: []GdString,        // the hint text of each property
    group_texts: []GdString,           // name and prefix of each group: two entries
    property_classes: []GdStringName,  // the class of an OBJECT property (its hint text with the hint RESOURCE_TYPE)
    virtual_names: []GdStringName,
    signal_infos: [][MAX_ARGUMENTS]GdPropertyInfo,
    property_infos: [][MAX_ARGUMENTS + 1]GdPropertyInfo,
}

@(private)
registered: []^Class
@(private)
empty_name: GdStringName
@(private)
empty_string: GdString              // the hint of every property: Godot reads it, so it has to be a real String
@(private)
metadata: [MAX_ARGUMENTS]u32

@(private)
variantTypeOf :: proc "contextless" (kind: ValueKind) -> GdVariantType {
    switch kind {
    case .BOOL: return .BOOL
    case .INT: return .INT
    case .STRING: return .STRING
    case .BYTES: return .PACKED_BYTE_ARRAY
    case .FLOAT: return .FLOAT
    case .VECTOR2: return .VECTOR2
    case .VECTOR3: return .VECTOR3
    case .ARRAY: return .ARRAY
    case .DICTIONARY: return .DICTIONARY
    case .OBJECT: return .OBJECT
    case .PACKED_INTS: return .PACKED_INT64_ARRAY
    case .PACKED_FLOATS: return .PACKED_FLOAT64_ARRAY
    case .PACKED_STRINGS: return .PACKED_STRING_ARRAY
    case .PACKED_INT32S: return .PACKED_INT32_ARRAY
    case .PACKED_FLOAT32S: return .PACKED_FLOAT32_ARRAY
    case .PACKED_VECTOR2S: return .PACKED_VECTOR2_ARRAY
    case .PACKED_VECTOR3S: return .PACKED_VECTOR3_ARRAY
    case .PACKED_COLORS: return .PACKED_COLOR_ARRAY
    case .VARIANT: return .NIL
    case .VECTOR2I: return .VECTOR2I
    case .VECTOR3I: return .VECTOR3I
    case .VECTOR4: return .VECTOR4
    case .VECTOR4I: return .VECTOR4I
    case .RECT2: return .RECT2
    case .RECT2I: return .RECT2I
    case .COLOR: return .COLOR
    case .QUATERNION: return .QUATERNION
    case .PLANE: return .PLANE
    case .AABB: return .AABB
    case .TRANSFORM2D: return .TRANSFORM2D
    case .BASIS: return .BASIS
    case .TRANSFORM3D: return .TRANSFORM3D
    case .PROJECTION: return .PROJECTION
    case .STRING_NAME: return .STRING_NAME
    case .NODE_PATH: return .NODE_PATH
    case .CALLABLE: return .CALLABLE
    case .RID: return .RID
    case .SIGNAL: return .SIGNAL
    case .PACKED_VECTOR4S: return .PACKED_VECTOR4_ARRAY
    case .NONE: return .NIL
    }
    return .NIL
}

// What the engine is told about an argument or a result: stored and editable; a VARIANT is the type NIL with the flag that says "this nil is any type" (PROPERTY_USAGE_NIL_IS_VARIANT)
@(private)
usageOf :: proc "contextless" (kind: ValueKind) -> u32 {
    return 6 | (1 << 17 if kind == .VARIANT else 0)
}

// The Variant call: the arguments are Variants, converted to values; the result goes back into a Variant
@(private)
callMethod :: proc "c" (userdata: rawptr, instance: GdInstance, args: [^]rawptr, argument_count: GdInt, result: ^GdVariant, error: ^GdCallError) {
    context = defaultContext()
    method: ^Method = cast(^Method)userdata
    if int(argument_count) < len(method.arguments) {
        error.error, error.expected = .TOO_FEW_ARGUMENTS, i32(len(method.arguments))
        return
    }
    for kind, i in method.arguments {
        variant: ^GdVariant = cast(^GdVariant)args[i]
        // null is a NIL Variant: it is an object argument too (`child = null`)
        if kind != .VARIANT && gd.variant_get_type(variant) != variantTypeOf(kind) && !(kind == .OBJECT && gd.variant_get_type(variant) == .NIL) {
            error.error, error.argument, error.expected = .INVALID_ARGUMENT, i32(i), i32(variantTypeOf(kind))
            return
        }
    }
    scope: CallScope = callBegin()
    defer callEnd(scope)
    values: [MAX_ARGUMENTS]Value
    for kind, i in method.arguments {
        variant: ^GdVariant = cast(^GdVariant)args[i]
        switch kind {
        case .INT:
            gd.to_int(&values[i].number, variant)
        case .BOOL:
            flag: GdBool
            gd.to_bool(&flag, variant)
            values[i].number = i64(flag)
        case .STRING:
            string_value: GdString
            gd.to_string(&string_value, variant)
            buffer: []u8 = make([]u8, ARGUMENT_TEXT, context.temp_allocator)
            values[i].text = buffer[:stringRead(&string_value, buffer)]
            gd.destroy_string(&string_value)
        case .BYTES:
            array: GdBytes
            gd.to_bytes(&array, variant)
            values[i].text = readBytes(&array, context.temp_allocator)
            gd.bytes_destroy(&array)
        case .FLOAT:
            gd.to_float(&values[i].real[0], variant)
        case .VECTOR2:
            native: [2]f32
            gd.to_vector2(&native, variant)
            values[i].real = {f64(native[0]), f64(native[1]), 0, 0}
        case .VECTOR3:
            native: [3]f32
            gd.to_vector3(&native, variant)
            values[i].real = {f64(native[0]), f64(native[1]), f64(native[2]), 0}
        case .ARRAY:
            array: GdArray
            gd.to_array(&array, variant)
            values[i].items = readArray(&array, context.temp_allocator)
            gd.array_destroy(&array)
        case .DICTIONARY:
            dictionary: GdArray
            gd.to_dictionary(&dictionary, variant)
            values[i].keys, values[i].items = readDictionary(&dictionary, context.temp_allocator)
            gd.dictionary_destroy(&dictionary)
        case .OBJECT:
            if gd.variant_get_type(variant) == .OBJECT { gd.to_object(&values[i].object, variant) }
        case .PACKED_INTS:
            array: GdBytes
            gd.packed_ints.to(&array, variant)
            values[i].ints = readPackedInts(&array, context.temp_allocator)
            gd.packed_ints.destroy(&array)
        case .PACKED_FLOATS:
            array: GdBytes
            gd.packed_floats.to(&array, variant)
            values[i].floats = readPackedFloats(&array, context.temp_allocator)
            gd.packed_floats.destroy(&array)
        case .PACKED_STRINGS:
            array: GdBytes
            gd.packed_strings.to(&array, variant)
            values[i].items = readPackedStrings(&array, context.temp_allocator)
            gd.packed_strings.destroy(&array)
        case .PACKED_INT32S, .PACKED_FLOAT32S, .PACKED_VECTOR2S, .PACKED_VECTOR3S, .PACKED_COLORS, .PACKED_VECTOR4S:
            ops, _ := packedOpsOf(kind)
            array: GdBytes
            ops.to(&array, variant)
            values[i] = readPackedNumeric(kind, &array, context.temp_allocator)
            ops.destroy(&array)
        case .VARIANT:
            values[i] = variantToValue(variant, context.temp_allocator)
        case .VECTOR2I, .VECTOR3I, .VECTOR4, .VECTOR4I, .RECT2, .RECT2I, .COLOR, .QUATERNION, .PLANE, .AABB, .TRANSFORM2D, .BASIS, .TRANSFORM3D, .PROJECTION:
            values[i] = variantToPod(variant, kind, context.temp_allocator)
        case .STRING_NAME, .NODE_PATH:
            values[i] = variantToName(variant, kind, context.temp_allocator)
        case .CALLABLE:
            gd.type_to[GdVariantType.CALLABLE](&values[i].callable, variant)       // a copy: destroyed after the call
        case .RID: gd.type_to[GdVariantType.RID](&values[i].number, variant)
        case .SIGNAL: gd.type_to[GdVariantType.SIGNAL](&values[i].signal, variant)          // a copy, like a Callable
        case .NONE:
        }
        if kind != .VARIANT { values[i].kind = kind }
    }
    answer: Value = method.call(instance, values[:len(method.arguments)])
    for kind, i in method.arguments {
        if kind == .CALLABLE { gd.type_destroy[GdVariantType.CALLABLE](&values[i].callable) }
        if kind == .SIGNAL { gd.type_destroy[GdVariantType.SIGNAL](&values[i].signal) }
    }
    switch method.result {
    case .NONE:
    case .BOOL: variantBool(result, answer.number != 0)
    case .INT: variantInt(result, answer.number)
    case .STRING: variantString(result, answer.text)
    case .BYTES: variantBytes(result, answer.text)
    case .FLOAT: variantFloat(result, answer.real[0])
    case .VECTOR2: variantVector2(result, answer.real)
    case .VECTOR3: variantVector3(result, answer.real)
    case .ARRAY: variantArray(result, answer.items, answer.element_class)
    case .DICTIONARY: variantDictionary(result, answer.keys, answer.items)
    case .OBJECT: variantObject(result, answer.object)
    case .PACKED_INTS: variantPackedInts(result, answer.ints)
    case .PACKED_FLOATS: variantPackedFloats(result, answer.floats)
    case .PACKED_STRINGS: variantPackedStrings(result, answer.items)
    case .PACKED_INT32S, .PACKED_FLOAT32S, .PACKED_VECTOR2S, .PACKED_VECTOR3S, .PACKED_COLORS, .PACKED_VECTOR4S: variantPackedNumeric(result, method.result, answer)
    case .VARIANT: valueToVariant(result, answer)
    case .VECTOR2I, .VECTOR3I, .VECTOR4, .VECTOR4I, .RECT2, .RECT2I, .COLOR, .QUATERNION, .PLANE, .AABB, .TRANSFORM2D, .BASIS, .TRANSFORM3D, .PROJECTION: podToVariant(result, method.result, answer)
    case .STRING_NAME, .NODE_PATH: nameToVariant(result, method.result, answer.text)
    case .CALLABLE: gd.type_from[GdVariantType.CALLABLE](result, &answer.callable)
    case .RID: gd.type_from[GdVariantType.RID](result, &answer.number)
    case .SIGNAL: gd.type_from[GdVariantType.SIGNAL](result, &answer.signal)
    }
}

// The native call: the arguments and the result are the engine's own types
@(private)
ptrCallMethod :: proc "c" (userdata: rawptr, instance: GdInstance, args: [^]rawptr, result: rawptr) {
    context = defaultContext()
    method: ^Method = cast(^Method)userdata
    scope: CallScope = callBegin()
    defer callEnd(scope)
    values: [MAX_ARGUMENTS]Value
    for kind, i in method.arguments {
        switch kind {
        case .INT: values[i].number = (cast(^i64)args[i])^
        case .BOOL: values[i].number = i64((cast(^GdBool)args[i])^)
        case .STRING:
            buffer: []u8 = make([]u8, ARGUMENT_TEXT, context.temp_allocator)
            values[i].text = buffer[:stringRead(cast(^GdString)args[i], buffer)]
        case .BYTES: values[i].text = readBytes(args[i], context.temp_allocator)
        case .FLOAT: values[i].real[0] = (cast(^f64)args[i])^
        case .VECTOR2:
            native: ^[2]f32 = cast(^[2]f32)args[i]
            values[i].real = {f64(native[0]), f64(native[1]), 0, 0}
        case .VECTOR3:
            native: ^[3]f32 = cast(^[3]f32)args[i]
            values[i].real = {f64(native[0]), f64(native[1]), f64(native[2]), 0}
        case .ARRAY: values[i].items = readArray(args[i], context.temp_allocator)
        case .DICTIONARY: values[i].keys, values[i].items = readDictionary(args[i], context.temp_allocator)
        case .OBJECT: values[i].object = (cast(^rawptr)args[i])^
        case .PACKED_INTS: values[i].ints = readPackedInts(args[i], context.temp_allocator)
        case .PACKED_FLOATS: values[i].floats = readPackedFloats(args[i], context.temp_allocator)
        case .PACKED_STRINGS: values[i].items = readPackedStrings(args[i], context.temp_allocator)
        case .PACKED_INT32S, .PACKED_FLOAT32S, .PACKED_VECTOR2S, .PACKED_VECTOR3S, .PACKED_COLORS, .PACKED_VECTOR4S: values[i] = readPackedNumeric(kind, args[i], context.temp_allocator)
        case .VARIANT: values[i] = variantToValue(cast(^GdVariant)args[i], context.temp_allocator)
        case .VECTOR2I, .VECTOR3I, .VECTOR4, .VECTOR4I, .RECT2, .RECT2I, .COLOR, .QUATERNION, .PLANE, .AABB, .TRANSFORM2D, .BASIS, .TRANSFORM3D, .PROJECTION: values[i] = podRead(kind, args[i], context.temp_allocator)
        case .STRING_NAME, .NODE_PATH: values[i] = nameRead(kind, args[i], context.temp_allocator)
        case .CALLABLE: values[i].callable = (cast(^[2]u64)args[i])^        // the engine's own: used during the call, not destroyed
        case .SIGNAL: values[i].signal = (cast(^[2]u64)args[i])^
        case .RID: values[i].number = (cast(^i64)args[i])^
        case .NONE:
        }
        if kind != .VARIANT { values[i].kind = kind }
    }
    answer: Value = method.call(instance, values[:len(method.arguments)])
    switch method.result {
    case .NONE:
    case .BOOL: (cast(^GdBool)result)^ = 1 if answer.number != 0 else 0
    case .INT: (cast(^i64)result)^ = answer.number
    case .STRING: nativeString(result, answer.text)
    case .BYTES: makeBytes(result, answer.text)
    case .FLOAT: (cast(^f64)result)^ = answer.real[0]
    case .VECTOR2: (cast(^[2]f32)result)^ = {f32(answer.real[0]), f32(answer.real[1])}
    case .VECTOR3: (cast(^[3]f32)result)^ = {f32(answer.real[0]), f32(answer.real[1]), f32(answer.real[2])}
    case .ARRAY:
        constructArray(result, answer.items, answer.element_class)
    case .DICTIONARY:
        gd.dictionary_construct(result, nil)
        writeDictionary(result, answer.keys, answer.items)
    case .OBJECT: (cast(^rawptr)result)^ = answer.object
    case .PACKED_INTS:
        gd.packed_ints.construct(result, nil)
        writePackedInts(result, answer.ints)
    case .PACKED_FLOATS:
        gd.packed_floats.construct(result, nil)
        writePackedFloats(result, answer.floats)
    case .PACKED_STRINGS:
        gd.packed_strings.construct(result, nil)
        writePackedStrings(result, answer.items)
    case .PACKED_INT32S, .PACKED_FLOAT32S, .PACKED_VECTOR2S, .PACKED_VECTOR3S, .PACKED_COLORS, .PACKED_VECTOR4S:
        ops, _ := packedOpsOf(method.result)
        ops.construct(result, nil)
        writePackedNumeric(method.result, result, answer)
    case .VARIANT:
        (cast(^GdVariant)result)^ = {}                       // a nil Variant is all zero: what is not a value stays nil
        valueToVariant(cast(^GdVariant)result, answer)
    case .VECTOR2I, .VECTOR3I, .VECTOR4, .VECTOR4I, .RECT2, .RECT2I, .COLOR, .QUATERNION, .PLANE, .AABB, .TRANSFORM2D, .BASIS, .TRANSFORM3D, .PROJECTION: podWrite(method.result, result, answer)
    case .STRING_NAME, .NODE_PATH: nameWrite(method.result, result, answer.text)
    case .CALLABLE:
        source: [2]u64 = answer.callable
        arguments: [1]rawptr = {&source}
        gd.callable_copy(result, raw_data(arguments[:]))
    case .SIGNAL:
        source: [2]u64 = answer.signal
        arguments: [1]rawptr = {&source}
        gd.signal_copy(result, raw_data(arguments[:]))
    case .RID: (cast(^i64)result)^ = answer.number
    }
}

@(private)
createInstance :: proc "c" (class_userdata: rawptr, notify_postinitialize: GdBool) -> GdObject {
    context = defaultContext()
    class: ^Class = cast(^Class)class_userdata
    object: GdObject = gd.construct_object(&class.parent_id)
    instance: rawptr = class.create()
    gd.object_set_instance(object, &class.name_id, instance)
    if class.bind != nil { class.bind(instance, object) }
    return object
}

@(private)
isStatic :: proc "contextless" (class: ^Class, name: cstring) -> bool {
    for candidate in class.statics {
        if candidate == name { return true }
    }
    return false
}

// Hot reload (`reloadable = true` in the .gdextension file): the engine has unloaded the library and loaded it again, and asks for a new instance for every object that was made from the class. The
// object stays, its state is saved and restored by the engine through the properties of the class (the ones with a getter and a setter), so what is not a property is lost.
@(private)
recreateInstance :: proc "c" (class_userdata: rawptr, object: GdObject) -> GdInstance {
    context = defaultContext()
    class: ^Class = cast(^Class)class_userdata
    instance: rawptr = class.create()
    if class.bind != nil { class.bind(instance, object) }
    return instance
}

@(private)
freeInstance :: proc "c" (class_userdata: rawptr, instance: GdInstance) {
    context = defaultContext()
    class: ^Class = cast(^Class)class_userdata
    class.destroy(instance)
}

// What the parent has under this name (its own or inherited), "" when the name is free. A method named like a method (`get`, `call`, `get_name`, ...) would hide it: Godot 4.8 refuses every
// script that calls such a method. Named like a signal (`ready` of a Node) 4.8 does not register it.
@(private)
parentHasName :: proc(class: ^Class, name: cstring) -> string {
    singleton: GdStringName = stringName("ClassDB")
    database: rawptr = gd.get_singleton(&singleton)
    answer, ok := Call(database, "ClassDB", "class_has_method", 3860701026, {ValueText(string(class.parent)), ValueText(string(name))})
    if ok && answer.number != 0 { return "method" }
    answer, ok = Call(database, "ClassDB", "class_has_signal", 471820014, {ValueText(string(class.parent)), ValueText(string(name))})
    return "signal" if ok && answer.number != 0 else ""
}

@(private)
registerClass :: proc "c" (class: ^Class) {
    context = defaultContext()
    class.name_id = stringName(class.name)
    class.parent_id = stringName(class.parent)
    info: GdClassInfo4 = {
        is_exposed = 1,
        create_instance_func = createInstance,
        get_virtual_call_data_func = getVirtualData if len(class.virtuals) > 0 else nil,
        call_virtual_with_data_func = callVirtual if len(class.virtuals) > 0 else nil,
        free_instance_func = freeInstance,
        recreate_instance_func = recreateInstance,
        class_userdata = class,
    }
    gd.register_class(gd.library, &class.name_id, &class.parent_id, &info)
    class.virtual_names = make([]GdStringName, len(class.virtuals))
    for virtual, i in class.virtuals { class.virtual_names[i] = stringName(virtual.name) }
    count: int = len(class.methods)
    class.method_names = make([]GdStringName, count)
    class.method_infos = make([]GdMethodInfo, count)
    class.property_infos = make([][MAX_ARGUMENTS + 1]GdPropertyInfo, count)
    for &method, i in class.methods {
        assert(len(method.arguments) <= MAX_ARGUMENTS)
        class.method_names[i] = stringName(method.name)
        for kind, a in method.arguments {
            class.property_infos[i][a + 1] = {type = variantTypeOf(kind), name = &empty_name, class_name = &empty_name, hint_string = &empty_string, usage = usageOf(kind)}
        }
        class.property_infos[i][0] = {type = variantTypeOf(method.result), name = &empty_name, class_name = &empty_name, hint_string = &empty_string, usage = usageOf(method.result)}
        class.method_infos[i] = {
            name = &class.method_names[i],
            method_userdata = &method,
            call_func = callMethod,
            ptrcall_func = ptrCallMethod,
            method_flags = 1 | (32 if isStatic(class, method.name) else 0),     // normal, and static
            has_return_value = 1 if method.result != .NONE else 0,
            return_value_info = &class.property_infos[i][0] if method.result != .NONE else nil,
            argument_count = u32(len(method.arguments)),
            arguments_info = &class.property_infos[i][1] if len(method.arguments) > 0 else nil,
            arguments_metadata = raw_data(metadata[:]) if len(method.arguments) > 0 else nil,
        }
        if taken := parentHasName(class, method.name); taken != "" {
            message: cstring = fmt.ctprintf("%s.%s is not registered: %s has a %s of that name already, rename it", class.name, method.name, class.parent, taken)
            gd.print_error(message, "registerClass", #file, #line, 1)
            continue
        }
        gd.register_method(gd.library, &class.name_id, &class.method_infos[i])
    }
    class.property_names = make([]GdStringName, len(class.properties) * 3)
    class.property_hints = make([]GdString, len(class.properties))
    class.group_texts = make([]GdString, len(class.groups) * 2)
    class.property_classes = make([]GdStringName, len(class.properties))
    for property, i in class.properties {
        class.property_names[i * 3] = stringName(property.name)
        class.property_names[i * 3 + 1] = stringName(property.getter)
        class.property_names[i * 3 + 2] = stringName(property.setter if property.setter != nil else "")
        for group, g in class.groups {
            if group.before != property.name { continue }
            gd.string_new_utf8(&class.group_texts[g * 2], group.name if group.name != nil else "")
            gd.string_new_utf8(&class.group_texts[g * 2 + 1], group.prefix if group.prefix != nil else "")
            (gd.register_subgroup if group.sub else gd.register_group)(gd.library, &class.name_id, &class.group_texts[g * 2], &class.group_texts[g * 2 + 1])
        }
        hint_text: ^GdString = &empty_string
        hint: PropertyHint
        for candidate in class.hints {
            if candidate.property != property.name { continue }
            hint = candidate.hint
            if candidate.text != nil {
                gd.string_new_utf8(&class.property_hints[i], candidate.text)
                hint_text = &class.property_hints[i]
            }
        }
        class_name: ^GdStringName = &empty_name
        if property.kind == .OBJECT && hint == .RESOURCE_TYPE && hint_text != &empty_string {
            // the editor and the .tres loader need the class of the object: the hint text names it
            for candidate in class.hints {
                if candidate.property == property.name && candidate.text != nil {
                    class.property_classes[i] = stringName(candidate.text)
                    class_name = &class.property_classes[i]
                }
            }
        }
        info: GdPropertyInfo = {type = variantTypeOf(property.kind), name = &class.property_names[i * 3], hint = u32(hint), class_name = class_name, hint_string = hint_text, usage = usageOf(property.kind)}
        gd.register_property(gd.library, &class.name_id, &info, &class.property_names[i * 3 + 2], &class.property_names[i * 3 + 1])
    }
    for constant in class.constants {
        enum_name, name: GdStringName = stringName(constant.enum_name if constant.enum_name != nil else ""), stringName(constant.name)
        gd.register_constant(gd.library, &class.name_id, &enum_name, &name, GdInt(constant.value), 1 if constant.bitfield else 0)
    }
    class.signal_names = make([]GdStringName, len(class.signals))
    class.signal_infos = make([][MAX_ARGUMENTS]GdPropertyInfo, len(class.signals))
    for signal, i in class.signals {
        assert(len(signal.arguments) <= MAX_ARGUMENTS)
        class.signal_names[i] = stringName(signal.name)
        for kind, a in signal.arguments {
            class.signal_infos[i][a] = {type = variantTypeOf(kind), name = &empty_name, class_name = &empty_name, hint_string = &empty_string, usage = usageOf(kind)}
        }
        gd.register_signal(gd.library, &class.name_id, &class.signal_names[i], raw_data(class.signal_infos[i][:]), GdInt(len(signal.arguments)))
    }
}

// Calls a method of an engine object: `class` is the class that declares the method ("Node"), `hash` the one of extension_api.json for that method. The arguments and the result are Values
// (a result of another kind than the ones of ValueKind comes back as NONE); the text of a result lives in the temp allocator. Method binds are looked up once and kept (64 of them): the
// strings `class` and `method` should be literals (the cache compares their addresses). False when the engine refused the call (wrong argument kinds, a freed object).
Call :: proc(object: rawptr, class: cstring, method: cstring, hash: i64, arguments: []Value) -> (result: Value, ok: bool) {
    assert(len(arguments) <= MAX_ARGUMENTS)
    bind: rawptr = methodBind(class, method, hash)
    if bind == nil { return {}, false }
    variants: [MAX_ARGUMENTS]GdVariant
    pointers: [MAX_ARGUMENTS]^GdVariant
    for value, i in arguments {
        valueToVariant(&variants[i], value)
        pointers[i] = &variants[i]
    }
    answer: GdVariant
    error: GdCallError
    gd.method_bind_call(bind, object, raw_data(pointers[:]), GdInt(len(arguments)), &answer, &error)
    result = variantToValue(&answer, context.temp_allocator)
    gd.variant_destroy(&answer)
    for i in 0 ..< len(arguments) { gd.variant_destroy(&variants[i]) }
    return result, error.error == .OK
}

@(private)
BindEntry :: struct {
    class, method: cstring,
    hash: i64,
    bind: rawptr,
}

@(private)
binds: [64]BindEntry
@(private)
bind_count: int

@(private)
methodBind :: proc(class: cstring, method: cstring, hash: i64) -> rawptr {
    for i in 0 ..< bind_count {
        entry: ^BindEntry = &binds[i]
        if entry.class == class && entry.method == method && entry.hash == hash { return entry.bind }
    }
    class_name: GdStringName = stringName(class)
    method_name: GdStringName = stringName(method)
    bind: rawptr = gd.get_method_bind(&class_name, &method_name, GdInt(hash))
    if bind != nil && bind_count < len(binds) {
        binds[bind_count] = {class, method, hash, bind}
        bind_count += 1
    }
    return bind
}

// Emits a signal of an object (`object` is what `bind` gave): the connected callables run before it returns. False when the engine refused the call.
Emit :: proc(object: rawptr, signal: cstring, arguments: []Value) -> bool {
    assert(len(arguments) <= MAX_ARGUMENTS)
    name: GdStringName = stringName(signal)
    variants: [MAX_ARGUMENTS + 1]GdVariant
    pointers: [MAX_ARGUMENTS + 1]^GdVariant
    gd.from_string_name(&variants[0], &name)
    gd.destroy_string_name(&name)
    pointers[0] = &variants[0]
    for value, i in arguments {
        switch value.kind {
        case .INT: variantInt(&variants[i + 1], value.number)
        case .BOOL: variantBool(&variants[i + 1], value.number != 0)
        case .STRING: variantString(&variants[i + 1], value.text)
        case .BYTES: variantBytes(&variants[i + 1], value.text)
        case .FLOAT: variantFloat(&variants[i + 1], value.real[0])
        case .VECTOR2: variantVector2(&variants[i + 1], value.real)
        case .VECTOR3: variantVector3(&variants[i + 1], value.real)
        case .ARRAY: variantArray(&variants[i + 1], value.items, value.element_class)
        case .DICTIONARY: variantDictionary(&variants[i + 1], value.keys, value.items)
        case .OBJECT: variantObject(&variants[i + 1], value.object)
        case .PACKED_INTS: variantPackedInts(&variants[i + 1], value.ints)
        case .PACKED_FLOATS: variantPackedFloats(&variants[i + 1], value.floats)
        case .PACKED_STRINGS: variantPackedStrings(&variants[i + 1], value.items)
        case .PACKED_INT32S, .PACKED_FLOAT32S, .PACKED_VECTOR2S, .PACKED_VECTOR3S, .PACKED_COLORS, .PACKED_VECTOR4S: variantPackedNumeric(&variants[i + 1], value.kind, value)
        case .VECTOR2I, .VECTOR3I, .VECTOR4, .VECTOR4I, .RECT2, .RECT2I, .COLOR, .QUATERNION, .PLANE, .AABB, .TRANSFORM2D, .BASIS, .TRANSFORM3D, .PROJECTION: podToVariant(&variants[i + 1], value.kind, value)
        case .STRING_NAME, .NODE_PATH: nameToVariant(&variants[i + 1], value.kind, value.text)
        case .CALLABLE:
            source: [2]u64 = value.callable
            gd.type_from[GdVariantType.CALLABLE](&variants[i + 1], &source)
        case .SIGNAL:
            source: [2]u64 = value.signal
            gd.type_from[GdVariantType.SIGNAL](&variants[i + 1], &source)
        case .RID:
            source: i64 = value.number
            gd.type_from[GdVariantType.RID](&variants[i + 1], &source)
        case .VARIANT, .NONE:
        }
        pointers[i + 1] = &variants[i + 1]
    }
    result: GdVariant
    error: GdCallError
    gd.method_bind_call(gd.emit_signal_bind, object, raw_data(pointers[:]), GdInt(len(arguments) + 1), &result, &error)
    gd.variant_destroy(&result)
    for i in 0 ..< len(arguments) + 1 { gd.variant_destroy(&variants[i]) }
    return error.error == .OK
}

// The engine asks for a virtual by name; the Virtual row is the data it gives back when it calls. Nil: not overridden.
@(private)
getVirtualData :: proc "c" (class_userdata: rawptr, name: ^GdStringName, hash: u32) -> rawptr {
    class: ^Class = cast(^Class)class_userdata
    for i in 0 ..< len(class.virtuals) {
        if class.virtual_names[i][0] == name[0] { return &class.virtuals[i] }      // StringNames are interned: the same text is the same pointer
    }
    return nil
}

@(private)
callVirtual :: proc "c" (instance: GdInstance, name: ^GdStringName, call_data: rawptr, args: [^]rawptr, result: rawptr) {
    context = defaultContext()
    virtual: ^Virtual = cast(^Virtual)call_data
    delta: f64
    if args != nil { delta = (cast(^f64)args[0])^ }       // `_process` and `_physics_process` are the ones with an argument
    scope: CallScope = callBegin()
    defer callEnd(scope)
    virtual.call(instance, delta)
}

@(private)
initialize :: proc "c" (userdata: rawptr, level: GdInitializationLevel) {
    if level != .SCENE { return }
    context = defaultContext()
    empty_name = stringName("")
    gd.string_new_utf8(&empty_string, "")
    for class in registered { registerClass(class) }
}

@(private)
deinitialize :: proc "c" (userdata: rawptr, level: GdInitializationLevel) {
    if level != .SCENE { return }
    for class in registered { gd.unregister_class(gd.library, &class.name_id) }
}

// The body of the `entry_symbol` function: looks the interface up, and registers the classes when Godot reaches the scene level. Returns 1 (true) when the library can work with this Godot.
// `classes` has to live as long as the library (globals).
Entry :: proc "c" (get_proc_address: GetProcAddress, library: Library, initialization: ^Initialization, classes: []^Class) -> GdBool {
    if !interfaceLoad(get_proc_address, library) { return 0 }
    registered = classes
    initialization.minimum_initialization_level = .SCENE
    initialization.initialize = initialize
    initialization.deinitialize = deinitialize
    return 1
}

_ :: runtime
