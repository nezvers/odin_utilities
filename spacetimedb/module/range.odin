package spacetimedb_module

// Rows by a range of an index: the btree indexes are ordered, so "levels 3 to 9" or "the scores of this game below 20" read only those rows.
//
//     module.TableRange(players, {2}, module.Included(u32(3)), module.Excluded(u32(10)), nil, visit)
//     module.TableRange(players, {2}, module.Excluded(u32(3)), module.Bound(u32){}, nil, visit)     // everything above 3
//
// An index over several columns takes the values of its first ones in `prefix`, and the range is of the next column:
//
//     module.TableDeleteRange(scores, {1, 2}, module.Bound(u32){}, module.Excluded(u32(20)), prefix = {game})
//
// The values are written as `bsatn.WriteValue` writes them, so their Odin types have to be those of the columns: a `u64` for a `.U32` column is not the same bytes.

import "../bsatn"

BoundKind :: enum u8 {
    UNBOUNDED,          // no end on this side: the zero value
    INCLUDED,
    EXCLUDED,
}

Bound :: struct($T: typeid) {
    kind: BoundKind,
    value: T,
}

Included :: proc(value: $T) -> Bound(T) {
    return {kind = .INCLUDED, value = value}
}

Excluded :: proc(value: $T) -> Bound(T) {
    return {kind = .EXCLUDED, value = value}
}

@(private)
range_buffer: [4096]u8

// What the host wants to know of a range, as slices of `range_buffer`
@(private)
RangeKeys :: struct {
    index: IndexId,
    prefix, low, high: []u8,
    columns: u16,           // of the prefix
}

@(private)
writeBound :: proc(writer: ^bsatn.Writer, kind: BoundKind, value: any) {
    switch kind {
    case .INCLUDED:
        bsatn.WriteTag(writer, 0)
        bsatn.WriteValue(writer, value)
    case .EXCLUDED:
        bsatn.WriteTag(writer, 1)
        bsatn.WriteValue(writer, value)
    case .UNBOUNDED:
        bsatn.WriteTag(writer, 2)
    }
}

// False when the table has no index of these columns, the prefix is not shorter than the index or the values do not fit
@(private)
rangeKeys :: proc(table: Table, columns: []int, prefix: []any, low_kind: BoundKind, low: any, high_kind: BoundKind, high: any) -> (keys: RangeKeys, ok: bool) {
    keys.index = indexId(table, columns) or_return
    if len(prefix) >= len(columns) { return }
    writer: bsatn.Writer = bsatn.WriterMake(range_buffer[:])
    for value in prefix { bsatn.WriteValue(&writer, value) }
    prefix_end: int = writer.length
    writeBound(&writer, low_kind, low)
    low_end: int = writer.length
    writeBound(&writer, high_kind, high)
    if bsatn.WriterFailed(&writer) { return }
    keys.prefix, keys.low, keys.high = range_buffer[:prefix_end], range_buffer[prefix_end:low_end], range_buffer[low_end:writer.length]
    keys.columns = u16(len(prefix))
    return keys, true
}

@(private)
rangeScan :: proc(keys: RangeKeys, user: rawptr, each: proc(user: rawptr, row: ^bsatn.Reader) -> bool) -> bool {
    iterator: RowIter
    status: u16 = host_index_scan_range(keys.index, raw_data(keys.prefix), uint(len(keys.prefix)), keys.columns,
        raw_data(keys.low), uint(len(keys.low)), raw_data(keys.high), uint(len(keys.high)), &iterator)
    if status != 0 { return false }
    return readRows(iterator, user, each)
}

@(private)
rangeDelete :: proc(keys: RangeKeys) -> (deleted: u32, ok: bool) {
    status: u16 = host_delete_by_index_range(keys.index, raw_data(keys.prefix), uint(len(keys.prefix)), keys.columns,
        raw_data(keys.low), uint(len(keys.low)), raw_data(keys.high), uint(len(keys.high)), &deleted)
    return deleted, status == 0          // the count is read after the call that writes it
}

// Calls `each` (see TableScan) for every row in the range, in the order of the index. `columns` are those of the index, `prefix` the values of its first ones; the range is of the column after them.
// False when there is no such index, the values do not fit or a row does not.
TableRange :: proc(table: Table, columns: []int, low, high: Bound($T), user: rawptr, each: proc(user: rawptr, row: ^bsatn.Reader) -> bool, prefix: []any = nil) -> bool {
    keys, ok := rangeKeys(table, columns, prefix, low.kind, low.value, high.kind, high.value)
    return ok && rangeScan(keys, user, each)
}

// Deletes the rows in the range; returns how many
TableDeleteRange :: proc(table: Table, columns: []int, low, high: Bound($T), prefix: []any = nil) -> (deleted: u32, ok: bool) {
    keys, found := rangeKeys(table, columns, prefix, low.kind, low.value, high.kind, high.value)
    if !found { return 0, false }
    return rangeDelete(keys)
}
