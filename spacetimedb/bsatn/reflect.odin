package bsatn

// Any value as BSATN by its Odin type, so that a row or the arguments of a reducer need no code of their own:
//
//     Player :: struct { id: u64, name: string, team: Team, at: Position, tags: []string, score: Maybe(u32) }
//     WriteValue(&writer, player)
//     ok: bool = ReadValue(&reader, &player)
//
// bool, the integers of a fixed size, f32, f64, string, `[32]u8` (u256), Identity, ConnectionId, Timestamp, TimeDuration and ScheduleAt; a struct is its fields, a slice its length and items,
// `Maybe(T)` an option, an enum the place of its value among the declared ones, a union of several types the place of the variant it holds and then that value (a nil union has no form:
// `#no_nil` makes the first variant the zero value). Anything else (int, pointers, maps) fails the Writer or Reader.
// Read strings point into the bytes of the reader; slices are made with `context.allocator`.

import "base:runtime"
import "core:mem"
import "core:reflect"

// Appends `value`; `WriterFailed` says afterwards whether it fit and every type of it has a form on the wire
WriteValue :: proc(writer: ^Writer, value: any) {
    writeAny(writer, type_info_of(value.id), value.data)
}

// Reads a whole `T` into `out`. False when the bytes end too early, hold a tag that the type does not have, or a type has no form on the wire.
ReadValue :: proc(reader: ^Reader, out: ^$T) -> bool {
    readAny(reader, type_info_of(T), out)
    return !reader.failed
}

// `int` and `uint` are 4 bytes in a module and 8 in most clients: a row with one would not be the same row on both sides
@(private)
fixedInteger :: proc(info: ^runtime.Type_Info, variant: ^runtime.Type_Info_Integer) -> bool {
    base: typeid = runtime.type_info_base(info).id
    return base != int && base != uint && base != uintptr && variant.endianness != .Big
}

@(private)
writeAny :: proc(writer: ^Writer, info: ^runtime.Type_Info, data: rawptr) {
    switch info.id {
    case ScheduleAt:
        WriteScheduleAt(writer, (cast(^ScheduleAt)data)^)
        return
    }
    #partial switch variant in runtime.type_info_base(info).variant {
    case ^runtime.Type_Info_Boolean:
        if info.size == 1 {
            WriteRaw(writer, mem.byte_slice(data, 1))
            return
        }
    case ^runtime.Type_Info_Integer:
        if fixedInteger(info, variant) {
            WriteRaw(writer, mem.byte_slice(data, info.size))        // little endian, as wasm and the usual processors are
            return
        }
    case ^runtime.Type_Info_Float:
        if info.size >= 4 {
            WriteRaw(writer, mem.byte_slice(data, info.size))
            return
        }
    case ^runtime.Type_Info_String:
        if !variant.is_cstring {
            WriteString(writer, (cast(^string)data)^)
            return
        }
    case ^runtime.Type_Info_Array:
        // u256 and the distinct arrays of bytes Identity and ConnectionId
        if variant.elem.id == u8 && (variant.count == 32 || info.id == ConnectionId) {
            WriteRaw(writer, mem.byte_slice(data, variant.count))
            return
        }
    case ^runtime.Type_Info_Slice:
        slice: ^runtime.Raw_Slice = cast(^runtime.Raw_Slice)data
        WriteLength(writer, slice.len)
        for i in 0 ..< slice.len { writeAny(writer, variant.elem, rawptr(uintptr(slice.data) + uintptr(i * variant.elem_size))) }
        return
    case ^runtime.Type_Info_Struct:
        if .raw_union not_in variant.flags {
            for i in 0 ..< int(variant.field_count) { writeAny(writer, variant.types[i], rawptr(uintptr(data) + variant.offsets[i])) }
            return
        }
    case ^runtime.Type_Info_Union:
        if len(variant.variants) == 1 {
            if reflect.union_variant_typeid(any{data, info.id}) == nil {
                WriteTag(writer, 1)
            } else {
                WriteTag(writer, 0)
                writeAny(writer, variant.variants[0], data)
            }
            return
        }
        held: typeid = reflect.union_variant_typeid(any{data, info.id})
        for candidate, i in variant.variants {
            if candidate.id == held {
                WriteTag(writer, u8(i))
                writeAny(writer, candidate, data)
                return
            }
        }
    case ^runtime.Type_Info_Enum:
        value: any = {data, variant.base.id}
        number, is_number := reflect.as_i64(value)
        if is_number {
            for declared, i in variant.values {
                if i64(declared) == number {
                    WriteTag(writer, u8(i))
                    return
                }
            }
        }
    }
    writer.overflow = true
}

@(private)
readInto :: proc(reader: ^Reader, data: rawptr, size: int) {
    bytes: []u8 = ReadRaw(reader, size)
    if len(bytes) == size { mem.copy(data, raw_data(bytes), size) }
}

@(private)
readAny :: proc(reader: ^Reader, info: ^runtime.Type_Info, data: rawptr) {
    if reader.failed { return }
    switch info.id {
    case ScheduleAt:
        (cast(^ScheduleAt)data)^ = ReadScheduleAt(reader)
        return
    }
    #partial switch variant in runtime.type_info_base(info).variant {
    case ^runtime.Type_Info_Boolean:
        if info.size == 1 {
            (cast(^bool)data)^ = ReadBool(reader)
            return
        }
    case ^runtime.Type_Info_Integer:
        if fixedInteger(info, variant) {
            readInto(reader, data, info.size)
            return
        }
    case ^runtime.Type_Info_Float:
        if info.size >= 4 {
            readInto(reader, data, info.size)
            return
        }
    case ^runtime.Type_Info_String:
        if !variant.is_cstring {
            (cast(^string)data)^ = ReadString(reader)
            return
        }
    case ^runtime.Type_Info_Array:
        if variant.elem.id == u8 && (variant.count == 32 || info.id == ConnectionId) {
            readInto(reader, data, variant.count)
            return
        }
    case ^runtime.Type_Info_Slice:
        count: int = ReadLength(reader, 1)
        slice: ^runtime.Raw_Slice = cast(^runtime.Raw_Slice)data
        slice^ = {}
        if count == 0 { return }
        items, error := mem.alloc(count * variant.elem_size, variant.elem.align)
        if error != nil { break }
        slice^ = {items, count}
        for i in 0 ..< count { readAny(reader, variant.elem, rawptr(uintptr(items) + uintptr(i * variant.elem_size))) }
        return
    case ^runtime.Type_Info_Struct:
        if .raw_union not_in variant.flags {
            for i in 0 ..< int(variant.field_count) { readAny(reader, variant.types[i], rawptr(uintptr(data) + variant.offsets[i])) }
            return
        }
    case ^runtime.Type_Info_Union:
        if len(variant.variants) == 1 {
            mem.zero(data, info.size)
            switch ReadTag(reader) {
            case 0:
                readAny(reader, variant.variants[0], data)
                reflect.set_union_variant_typeid(any{data, info.id}, variant.variants[0].id)
            case 1:
            case: reader.failed = true
            }
            return
        }
        tag: int = int(ReadTag(reader))
        if tag < len(variant.variants) {
            mem.zero(data, info.size)
            readAny(reader, variant.variants[tag], data)
            reflect.set_union_variant_typeid(any{data, info.id}, variant.variants[tag].id)
            return
        }
    case ^runtime.Type_Info_Enum:
        tag: int = int(ReadTag(reader))
        if tag < len(variant.values) {
            number: i64 = i64(variant.values[tag])
            mem.copy(data, &number, info.size)
            return
        }
    }
    reader.failed = true
}
