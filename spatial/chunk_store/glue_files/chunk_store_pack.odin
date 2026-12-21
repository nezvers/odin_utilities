#+build !js
package chunk_store_files

// All the chunks of a world in ONE file, for worlds with many thousands of chunks (a file per chunk, `ChunkFilesGenerate`, would be that many small files). The file is an append only
// log: a header (16 bytes: "CPAK", version, samples, 1 when materials follow) and then one fixed size record for every write of a chunk: the key, a checksum, the values and the
// materials. A chunk that is written again is appended again and the newest record wins; the index (a hash table in memory you give, key -> offset of the newest record) is built
// by reading the records once when the pack is opened. A record that is cut or fails its checksum ends the scan: everything before it is kept, the next write overwrites the rest,
// so a crash costs at most the last write. `ChunkPackCompact` writes the live records to a new file when the log has grown too much.
//
//   pack: Pack
//   entries: [PackIndexSize(MAX_CHUNKS)]PackEntry      // your memory: at least twice the chunks you expect
//   scratch: [PackRecordBytes(SAMPLES, true)]u8        // one record, used during the calls
//   ChunkPackOpen(&pack, "world.pack", SAMPLES, true, entries[:], scratch[:], generator, generator_user)
//   ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], &pack, ChunkPackGenerate, ChunkPackEvict)
//   ... ChunkStoreFlush(&store); ChunkPackClose(&pack)
//
// Limits: the index lives in memory (24 bytes a chunk of the world that has been saved, plus the empty half); a full index makes saves fail (`failed`), size it for the world.
// The file is opened by one program at a time. Little endian, as everywhere here.

import "core:os"
import "core:slice"
import cs ".."

PACK_MAGIC :: u32(0x4B415043)               // "CPAK"
PACK_VERSION :: u32(1)
PACK_HEADER_BYTES :: 16
PACK_RECORD_HEAD :: 32                      // key 3 x i64, checksum u32, 4 bytes spare

PackEntry :: struct {
    key:    cs.Key,
    offset: i64,                            // of the newest record of this chunk
    used:   bool,
}

Pack :: struct {
    file:           ^os.File,
    path:           string,
    samples:        int,
    materials:      bool,
    entries:        []PackEntry,
    scratch:        []u8,
    count:          int,                    // chunks in the index
    end:            i64,                    // where the next record goes (after the last valid one)
    generator:      cs.GenerateProc,
    generator_user: rawptr,
    loaded:         int,                    // counters for tests and tuning
    saved:          int,
    failed:         int,
    records:        int,                    // records in the file, live or replaced: compact when this is far above `count`
}

// Entries for a pack of `chunks` chunks: a power of two of at least twice that.
PackIndexSize :: proc(chunks: int) -> int {
    size: int = 8
    for size < chunks * 2 { size *= 2 }
    return size
}

PackRecordBytes :: proc(samples: int, materials: bool) -> int {
    return PACK_RECORD_HEAD + samples * 4 + (samples if materials else 0)
}

@(private)
checksum :: proc(data: []u8) -> u32 {
    h: u32 = 2166136261
    for b in data { h = (h ~ u32(b)) * 16777619 }
    return h
}

@(private)
packHash :: proc(key: cs.Key) -> int {
    h: u64 = 1469598103934665603
    for axis in 0 ..< 3 {
        h = (h ~ u64(key[axis])) * 1099511628211
        h ~= h >> 29
    }
    return int(h)
}

// The entry of a key: the one that holds it, or the empty one where it would go. nil when the table is full.
@(private)
packFind :: proc(pack: ^Pack, key: cs.Key) -> ^PackEntry {
    mask: int = len(pack.entries) - 1
    position: int = packHash(key) & mask
    for _ in 0 ..< len(pack.entries) {
        entry: ^PackEntry = &pack.entries[position]
        if !entry.used || entry.key == key { return entry }
        position = (position + 1) & mask
    }
    return nil
}

@(private)
packHeader :: proc(samples: int, materials: bool) -> [PACK_HEADER_BYTES]u8 {
    words: [4]u32 = {PACK_MAGIC, PACK_VERSION, u32(samples), 1 if materials else 0}
    out: [PACK_HEADER_BYTES]u8
    for word, i in words {
        for byte in 0 ..< 4 { out[i * 4 + byte] = u8(word >> u32(byte * 8)) }
    }
    return out
}

// Fills `record` (PackRecordBytes) from a key and the chunk's data.
@(private)
packEncode :: proc(record: []u8, key: cs.Key, values: []f32, materials: []u8) {
    for &b in record[:PACK_RECORD_HEAD] { b = 0 }
    for axis in 0 ..< 3 {
        word: u64 = u64(i64(key[axis]))
        for byte in 0 ..< 8 { record[axis * 8 + byte] = u8(word >> u32(byte * 8)) }
    }
    copy(record[PACK_RECORD_HEAD:], slice.to_bytes(values))
    if materials != nil { copy(record[PACK_RECORD_HEAD + len(values) * 4:], materials) }
    sum: u32 = checksum(record[PACK_RECORD_HEAD:])
    for byte in 0 ..< 4 { record[24 + byte] = u8(sum >> u32(byte * 8)) }
}

// Reads a record's key and checks its checksum; false for a record that is damaged.
@(private)
packDecodeKey :: proc(record: []u8) -> (key: cs.Key, ok: bool) {
    for axis in 0 ..< 3 {
        word: u64
        for byte in 0 ..< 8 { word |= u64(record[axis * 8 + byte]) << u32(byte * 8) }
        key[axis] = int(i64(word))
    }
    stored: u32
    for byte in 0 ..< 4 { stored |= u32(record[24 + byte]) << u32(byte * 8) }
    return key, stored == checksum(record[PACK_RECORD_HEAD:])
}

// Opens (or makes) the pack file and builds the index from its records. `entries` and `scratch` stay yours and must outlive the pack. False when the file has another chunk size, cannot
// be opened, or has more chunks than the index holds.
ChunkPackOpen :: proc(
    pack: ^Pack, path: string, samples: int, materials: bool, entries: []PackEntry, scratch: []u8, generator: cs.GenerateProc = nil, generator_user: rawptr = nil,
) -> bool {
    record_bytes: int = PackRecordBytes(samples, materials)
    assert(len(entries) >= 8 && len(entries) & (len(entries) - 1) == 0, "entries must be a power of two: PackIndexSize")
    assert(len(scratch) >= record_bytes, "scratch must hold one record: PackRecordBytes")
    pack^ = {path = path, samples = samples, materials = materials, entries = entries, scratch = scratch, generator = generator, generator_user = generator_user}
    for &entry in entries { entry = {} }
    existed: bool = os.exists(path)
    file, error := os.open(path, {.Read, .Write, .Create})
    if error != nil { return false }
    pack.file = file
    wanted: [PACK_HEADER_BYTES]u8 = packHeader(samples, materials)
    if !existed {
        _, e := os.write_at(file, wanted[:], 0)
        if e != nil {
            os.close(file)
            pack.file = nil
            return false
        }
        pack.end = PACK_HEADER_BYTES
        return true
    }
    size, _ := os.file_size(file)
    head: [PACK_HEADER_BYTES]u8
    got, _ := os.read_at(file, head[:], 0)
    if (size > 0 && size < PACK_HEADER_BYTES) || (got == PACK_HEADER_BYTES && head != wanted) {
        os.close(file)
        pack.file = nil
        return false
    }
    if size == 0 {
        // an empty file that was just created: a pack of no chunks
        _, _ = os.write_at(file, wanted[:], 0)
        pack.end = PACK_HEADER_BYTES
        return true
    }
    offset: i64 = PACK_HEADER_BYTES
    for offset + i64(record_bytes) <= size {
        n, e := os.read_at(file, scratch[:record_bytes], offset)
        if e != nil || n != record_bytes { break }
        key, valid := packDecodeKey(scratch[:record_bytes])
        if !valid { break }                          // a cut or damaged record ends the log
        entry: ^PackEntry = packFind(pack, key)
        if entry == nil {
            os.close(file)
            pack.file = nil
            return false
        }
        if !entry.used { pack.count += 1 }
        entry^ = {key = key, offset = offset, used = true}
        pack.records += 1
        offset += i64(record_bytes)
    }
    pack.end = offset
    if size > offset { _ = os.truncate(file, offset) }          // a cut record at the end is cut off for good
    return true
}

// The generate hook: the newest record of the chunk, else the generator.
ChunkPackGenerate :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    pack: ^Pack = cast(^Pack)user
    entry: ^PackEntry = packFind(pack, key) if pack.file != nil else nil
    if entry != nil && entry.used {
        record_bytes: int = PackRecordBytes(pack.samples, pack.materials)
        n, e := os.read_at(pack.file, pack.scratch[:record_bytes], entry.offset)
        stored, valid := packDecodeKey(pack.scratch[:record_bytes])
        if e == nil && n == record_bytes && valid && stored == key && len(values) == pack.samples {
            copy(slice.to_bytes(values), pack.scratch[PACK_RECORD_HEAD:][:pack.samples * 4])
            if materials != nil && pack.materials { copy(materials, pack.scratch[PACK_RECORD_HEAD + pack.samples * 4:][:pack.samples]) }
            pack.loaded += 1
            return
        }
        pack.failed += 1
    }
    for &v in values { v = 0 }
    for &m in materials { m = 0 }
    if pack.generator != nil { pack.generator(pack.generator_user, key, values, materials) }
}

// The evict hook: an edited chunk is appended as a new record and the index points at it. A chunk that was only read is dropped.
ChunkPackEvict :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8, edited: bool) {
    if !edited { return }
    pack: ^Pack = cast(^Pack)user
    if pack.file == nil || len(values) != pack.samples {
        pack.failed += 1
        return
    }
    entry: ^PackEntry = packFind(pack, key)
    if entry == nil {
        pack.failed += 1                               // the index is full
        return
    }
    record_bytes: int = PackRecordBytes(pack.samples, pack.materials)
    packEncode(pack.scratch[:record_bytes], key, values, materials if pack.materials else nil)
    _, e := os.write_at(pack.file, pack.scratch[:record_bytes], pack.end)
    if e != nil {
        pack.failed += 1
        return
    }
    if !entry.used { pack.count += 1 }
    entry^ = {key = key, offset = pack.end, used = true}
    pack.end += i64(record_bytes)
    pack.records += 1
    pack.saved += 1
}

// Writes the live records (the newest of every chunk) to a new file and replaces the pack with it; the index is rebuilt. Needs scratch for one record (the pack's own).
ChunkPackCompact :: proc(pack: ^Pack) -> bool {
    if pack.file == nil { return false }
    temp_buffer: [512]u8
    temp: string = tempPath(temp_buffer[:], pack.path)
    out, error := os.open(temp, {.Write, .Create, .Trunc})
    if error != nil { return false }
    head: [PACK_HEADER_BYTES]u8 = packHeader(pack.samples, pack.materials)
    if _, e := os.write_at(out, head[:], 0); e != nil {
        os.close(out)
        os.remove(temp)
        return false
    }
    record_bytes: int = PackRecordBytes(pack.samples, pack.materials)
    at: i64 = PACK_HEADER_BYTES
    for &entry in pack.entries {
        if !entry.used { continue }
        n, e := os.read_at(pack.file, pack.scratch[:record_bytes], entry.offset)
        if e != nil || n != record_bytes {
            os.close(out)
            os.remove(temp)
            return false
        }
        if _, we := os.write_at(out, pack.scratch[:record_bytes], at); we != nil {
            os.close(out)
            os.remove(temp)
            return false
        }
        at += i64(record_bytes)
    }
    os.close(out)
    os.close(pack.file)
    pack.file = nil
    os.remove(pack.path)
    if os.rename(temp, pack.path) != nil { return false }
    // the index follows the new file: the records went out in the order of the table
    moved: i64 = PACK_HEADER_BYTES
    for &entry in pack.entries {
        if !entry.used { continue }
        entry.offset = moved
        moved += i64(record_bytes)
    }
    file, open_error := os.open(pack.path, {.Read, .Write})
    if open_error != nil { return false }
    pack.file = file
    pack.end = at
    pack.records = pack.count
    return true
}

@(private)
tempPath :: proc(buffer: []u8, path: string) -> string {
    n: int = copy(buffer, path)
    n += copy(buffer[n:], ".tmp")
    return string(buffer[:n])
}

// Closes the file (the index stays in `entries`). Flush the store first.
ChunkPackClose :: proc(pack: ^Pack) {
    if pack.file != nil { os.close(pack.file) }
    pack.file = nil
}
