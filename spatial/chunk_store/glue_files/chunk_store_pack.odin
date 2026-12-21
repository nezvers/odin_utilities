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
// Two ways to keep the index. In memory (`ChunkPackOpen`): a hash table in your memory, 24 bytes a saved chunk plus the empty half, a full table makes saves fail (`failed`), size it
// for the world. On disk (`ChunkPackOpenDisk`): a second file next to the pack holds the hash table (32 byte buckets, linear probing, doubled when half full), so memory use does not
// grow with the world: a lookup is one to a few small reads, which the operating system's cache makes cheap for the chunks in use. The disk index is only a cache of the log: it
// remembers how far into the log it is current (`indexed_end`), so after a crash the records after that point are read again, and an index that is missing, damaged or longer
// than the log (the log lost its tail) is rebuilt from the log. `ChunkPackSync` writes the header (also done by close).
//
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
    index_file:     ^os.File,               // the disk index (nil: the index is `entries`)
    index_path:     string,
    capacity:       int,                    // buckets of the disk index
    compact_phase:  int,                    // 0 none, 1 copying records into the new file, 2 clearing the new-file mark of the index
    compact_file:   ^os.File,
    compact_at:     i64,
    compact_slot:   int,
}

// An index offset with this bit set points into the NEW file while a compaction runs (and is cleared again at its end), so lookups and writes can go on between the steps.
NEW_FILE :: i64(1) << 60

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

// ---------------------------------------------------------------------------------------------------------------------- the disk index

INDEX_MAGIC :: u32(0x58495043)              // "CPIX"
INDEX_HEADER_BYTES :: 64
BUCKET_BYTES :: 32                          // key 3 x i64, offset i64 (0: empty, a record is never at 0: the header is there)

@(private)
putWord :: proc(into: []u8, at: int, word: u64) {
    for byte in 0 ..< 8 { into[at + byte] = u8(word >> u32(byte * 8)) }
}

@(private)
getWord :: proc(from: []u8, at: int) -> u64 {
    word: u64
    for byte in 0 ..< 8 { word |= u64(from[at + byte]) << u32(byte * 8) }
    return word
}

@(private)
bucketAt :: proc(pack: ^Pack, position: int) -> (key: cs.Key, offset: i64, ok: bool) {
    bucket: [BUCKET_BYTES]u8
    n, e := os.read_at(pack.index_file, bucket[:], i64(INDEX_HEADER_BYTES + position * BUCKET_BYTES))
    if e != nil || n != BUCKET_BYTES { return {}, 0, false }
    for axis in 0 ..< 3 { key[axis] = int(i64(getWord(bucket[:], axis * 8))) }
    return key, i64(getWord(bucket[:], 24)), true
}

@(private)
writeBucket :: proc(pack: ^Pack, position: int, key: cs.Key, offset: i64) -> bool {
    bucket: [BUCKET_BYTES]u8
    for axis in 0 ..< 3 { putWord(bucket[:], axis * 8, u64(i64(key[axis]))) }
    putWord(bucket[:], 24, u64(offset))
    _, e := os.write_at(pack.index_file, bucket[:], i64(INDEX_HEADER_BYTES + position * BUCKET_BYTES))
    return e == nil
}

// The position of the key's bucket (found) or of the empty bucket where it goes (not found); -1 when the file cannot be read.
@(private)
diskFind :: proc(pack: ^Pack, key: cs.Key) -> (position: int, found: bool) {
    mask: int = pack.capacity - 1
    position = packHash(key) & mask
    for _ in 0 ..< pack.capacity {
        stored, offset, ok := bucketAt(pack, position)
        if !ok { return -1, false }
        if offset == 0 { return position, false }
        if stored == key { return position, true }
        position = (position + 1) & mask
    }
    return -1, false
}

// The offset of the newest record of a key: from the memory table or the disk index.
@(private)
packLookup :: proc(pack: ^Pack, key: cs.Key) -> (offset: i64, found: bool) {
    if pack.index_file == nil {
        entry: ^PackEntry = packFind(pack, key)
        if entry == nil || !entry.used { return 0, false }
        return entry.offset, true
    }
    position, hit := diskFind(pack, key)
    if !hit { return 0, false }
    _, offset, _ = bucketAt(pack, position)
    // an offset beyond the log is a leftover of a lost tail: not found
    if offset & NEW_FILE == 0 && offset + i64(PackRecordBytes(pack.samples, pack.materials)) > pack.end { return 0, false }
    return offset, true
}

// Sets the newest record of a key. False when the memory table is full or the disk index cannot be written.
@(private)
packSet :: proc(pack: ^Pack, key: cs.Key, offset: i64) -> bool {
    if pack.index_file == nil {
        entry: ^PackEntry = packFind(pack, key)
        if entry == nil { return false }
        if !entry.used { pack.count += 1 }
        entry^ = {key = key, offset = offset, used = true}
        return true
    }
    if (pack.count + 1) * 2 > pack.capacity && !diskGrow(pack) { return false }
    position, found := diskFind(pack, key)
    if position < 0 || !writeBucket(pack, position, key, offset) { return false }
    if !found { pack.count += 1 }
    return true
}

// Doubles the disk index: a new file with the entries of the old one, which replaces it.
@(private)
diskGrow :: proc(pack: ^Pack) -> bool {
    temp_buffer: [512]u8
    temp: string = tempPath(temp_buffer[:], pack.index_path)
    old_file: ^os.File = pack.index_file
    old_capacity: int = pack.capacity
    kept: int = pack.count
    new_file, error := os.open(temp, {.Read, .Write, .Create, .Trunc})
    if error != nil { return false }
    pack.index_file = new_file
    pack.capacity = old_capacity * 2
    ok: bool = diskFormat(pack)
    for position in 0 ..< old_capacity {
        if !ok { break }
        bucket: [BUCKET_BYTES]u8
        n, e := os.read_at(old_file, bucket[:], i64(INDEX_HEADER_BYTES + position * BUCKET_BYTES))
        if e != nil || n != BUCKET_BYTES { ok = false; break }
        offset: i64 = i64(getWord(bucket[:], 24))
        if offset == 0 { continue }
        key: cs.Key
        for axis in 0 ..< 3 { key[axis] = int(i64(getWord(bucket[:], axis * 8))) }
        place, _ := diskFind(pack, key)
        ok = place >= 0 && writeBucket(pack, place, key, offset)
    }
    if !ok {
        os.close(new_file)
        os.remove(temp)
        pack.index_file = old_file
        pack.capacity = old_capacity
        pack.count = kept
        return false
    }
    os.close(new_file)
    os.close(old_file)
    os.remove(pack.index_path)
    if os.rename(temp, pack.index_path) != nil { return false }
    file, open_error := os.open(pack.index_path, {.Read, .Write})
    if open_error != nil { return false }
    pack.index_file = file
    pack.count = kept
    return diskHeader(pack)
}

// An empty disk index of `pack.capacity` buckets: the header and zeroed buckets.
@(private)
diskFormat :: proc(pack: ^Pack) -> bool {
    if os.truncate(pack.index_file, 0) != nil { return false }
    zero: [BUCKET_BYTES * 64]u8
    total: int = pack.capacity * BUCKET_BYTES
    written: int
    for written < total {
        step: int = min(len(zero), total - written)
        if _, e := os.write_at(pack.index_file, zero[:step], i64(INDEX_HEADER_BYTES + written)); e != nil { return false }
        written += step
    }
    pack.count = 0
    return diskHeader(pack)
}

// Writes the header of the disk index: what it holds and how far into the log it is current.
@(private)
diskHeader :: proc(pack: ^Pack) -> bool {
    if pack.compact_phase != 0 { return true }          // the header stays invalid until the compaction is over: its offsets are marked
    head: [INDEX_HEADER_BYTES]u8
    putWord(head[:], 0, u64(INDEX_MAGIC) | u64(PACK_VERSION) << 32)
    putWord(head[:], 8, u64(pack.samples) | (u64(1) << 40 if pack.materials else 0))
    putWord(head[:], 16, u64(pack.capacity))
    putWord(head[:], 24, u64(pack.count))
    putWord(head[:], 32, u64(pack.end))
    putWord(head[:], 40, u64(INDEX_MAGIC) ~ u64(pack.capacity) ~ u64(pack.end) ~ u64(pack.count))     // a check that the header was written whole
    _, e := os.write_at(pack.index_file, head[:], 0)
    return e == nil
}

// Reads the header of an existing disk index: false when it does not belong to this pack (other chunk size), is damaged, or has the wrong size.
@(private)
diskReadHeader :: proc(pack: ^Pack) -> (indexed_end: i64, ok: bool) {
    head: [INDEX_HEADER_BYTES]u8
    n, e := os.read_at(pack.index_file, head[:], 0)
    if e != nil || n != INDEX_HEADER_BYTES { return }
    magic: u64 = getWord(head[:], 0)
    flags: u64 = getWord(head[:], 8)
    capacity: int = int(getWord(head[:], 16))
    count: int = int(getWord(head[:], 24))
    end: u64 = getWord(head[:], 32)
    if magic != u64(INDEX_MAGIC) | u64(PACK_VERSION) << 32 { return }
    if flags != u64(pack.samples) | (u64(1) << 40 if pack.materials else 0) { return }
    if getWord(head[:], 40) != u64(INDEX_MAGIC) ~ u64(capacity) ~ end ~ u64(count) { return }
    size, _ := os.file_size(pack.index_file)
    if capacity < 8 || capacity & (capacity - 1) != 0 || size != i64(INDEX_HEADER_BYTES + capacity * BUCKET_BYTES) { return }
    pack.capacity = capacity
    pack.count = count
    return i64(end), true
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

// Opens the log file, makes it when it is not there, checks the header. `size` is the file size, `fresh` says there is no record to read.
@(private)
openLog :: proc(pack: ^Pack) -> (size: i64, fresh: bool, ok: bool) {
    if !os.exists(pack.path) {
        // a compaction that died between removing the old log and renaming the new one: the new file is complete
        temp_buffer: [512]u8
        _ = os.rename(tempPath(temp_buffer[:], pack.path), pack.path)
    }
    existed: bool = os.exists(pack.path)
    file, error := os.open(pack.path, {.Read, .Write, .Create})
    if error != nil { return 0, false, false }
    pack.file = file
    wanted: [PACK_HEADER_BYTES]u8 = packHeader(pack.samples, pack.materials)
    size, _ = os.file_size(file)
    head: [PACK_HEADER_BYTES]u8
    got, _ := os.read_at(file, head[:], 0)
    if (size > 0 && size < PACK_HEADER_BYTES) || (got == PACK_HEADER_BYTES && head != wanted) {
        os.close(file)
        pack.file = nil
        return 0, false, false
    }
    if !existed || size == 0 {
        if _, e := os.write_at(file, wanted[:], 0); e != nil {
            os.close(file)
            pack.file = nil
            return 0, false, false
        }
        pack.end = PACK_HEADER_BYTES
        return PACK_HEADER_BYTES, true, true
    }
    return size, false, true
}

// Reads the records from `from` to the end of the valid log into the index; the first cut or damaged record ends it and the file is cut there. Returns how many it read.
@(private)
scanLog :: proc(pack: ^Pack, from, size: i64) -> (read: int, ok: bool) {
    record_bytes: int = PackRecordBytes(pack.samples, pack.materials)
    offset: i64 = from
    for offset + i64(record_bytes) <= size {
        n, e := os.read_at(pack.file, pack.scratch[:record_bytes], offset)
        if e != nil || n != record_bytes { break }
        key, valid := packDecodeKey(pack.scratch[:record_bytes])
        if !valid { break }
        if !packSet(pack, key, offset) { return read, false }
        pack.records += 1
        read += 1
        offset += i64(record_bytes)
    }
    pack.end = offset
    if size > offset { _ = os.truncate(pack.file, offset) }          // a cut record at the end is cut off for good
    return read, true
}

@(private)
closeAll :: proc(pack: ^Pack) {
    if pack.file != nil { os.close(pack.file) }
    if pack.index_file != nil { os.close(pack.index_file) }
    pack.file = nil
    pack.index_file = nil
}

// Opens (or makes) the pack file and builds the index in memory from its records. `entries` and `scratch` stay yours and must outlive the pack. False when the file has another
// chunk size, cannot be opened, or has more chunks than the index holds.
ChunkPackOpen :: proc(
    pack: ^Pack, path: string, samples: int, materials: bool, entries: []PackEntry, scratch: []u8, generator: cs.GenerateProc = nil, generator_user: rawptr = nil,
) -> bool {
    assert(len(entries) >= 8 && len(entries) & (len(entries) - 1) == 0, "entries must be a power of two: PackIndexSize")
    assert(len(scratch) >= PackRecordBytes(samples, materials), "scratch must hold one record: PackRecordBytes")
    pack^ = {path = path, samples = samples, materials = materials, entries = entries, scratch = scratch, generator = generator, generator_user = generator_user}
    for &entry in entries { entry = {} }
    size, fresh, ok := openLog(pack)
    if !ok { return false }
    if fresh { return true }
    _, scanned := scanLog(pack, PACK_HEADER_BYTES, size)
    if !scanned {
        closeAll(pack)
        return false
    }
    return true
}

// Opens the pack with the index on disk (`index_path`, a file of its own), so memory does not grow with the world. `buckets` is the starting size of a new index (a power of two,
// it doubles as the world grows). An index that is missing, damaged, of another chunk size or longer than the log is rebuilt from the log; one that is behind the log (a crash) reads
// the records it has not seen.
ChunkPackOpenDisk :: proc(
    pack: ^Pack, path, index_path: string, samples: int, materials: bool, scratch: []u8, generator: cs.GenerateProc = nil, generator_user: rawptr = nil, buckets: int = 1024,
) -> bool {
    record_bytes: int = PackRecordBytes(samples, materials)
    assert(buckets >= 8 && buckets & (buckets - 1) == 0, "buckets must be a power of two")
    assert(len(scratch) >= record_bytes, "scratch must hold one record: PackRecordBytes")
    pack^ = {path = path, index_path = index_path, samples = samples, materials = materials, scratch = scratch, generator = generator, generator_user = generator_user}
    size, fresh, ok := openLog(pack)
    if !ok { return false }
    file, error := os.open(index_path, {.Read, .Write, .Create})
    if error != nil {
        closeAll(pack)
        return false
    }
    pack.index_file = file
    from: i64 = PACK_HEADER_BYTES
    indexed_end, valid := diskReadHeader(pack)
    if fresh || !valid || indexed_end < PACK_HEADER_BYTES || indexed_end > size || (indexed_end - PACK_HEADER_BYTES) % i64(record_bytes) != 0 {
        pack.capacity = buckets
        pack.end = size
        if !diskFormat(pack) {
            closeAll(pack)
            return false
        }
    } else {
        from = indexed_end
        pack.end = size
        pack.records = int((indexed_end - PACK_HEADER_BYTES) / i64(record_bytes))
    }
    if fresh { return true }
    read, scanned := scanLog(pack, from, size)
    if !scanned {
        closeAll(pack)
        return false
    }
    if read > 0 && from > PACK_HEADER_BYTES { diskRecount(pack) }          // the records after a stale header may already have buckets: count what is there
    _ = diskHeader(pack)
    return true
}

// Counts the used buckets again (after a crash the count of the header may be behind).
@(private)
diskRecount :: proc(pack: ^Pack) {
    pack.count = 0
    for position in 0 ..< pack.capacity {
        _, offset, ok := bucketAt(pack, position)
        if ok && offset != 0 { pack.count += 1 }
    }
}

// The generate hook: the newest record of the chunk, else the generator.
ChunkPackGenerate :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    pack: ^Pack = cast(^Pack)user
    offset: i64
    found: bool
    if pack.file != nil { offset, found = packLookup(pack, key) }
    if found {
        record_bytes: int = PackRecordBytes(pack.samples, pack.materials)
        from: ^os.File = pack.file
        if offset & NEW_FILE != 0 && pack.compact_phase == 1 { from = pack.compact_file }
        offset &= ~NEW_FILE
        n, e := os.read_at(from, pack.scratch[:record_bytes], offset)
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
    record_bytes: int = PackRecordBytes(pack.samples, pack.materials)
    packEncode(pack.scratch[:record_bytes], key, values, materials if pack.materials else nil)
    // while a compaction copies, new records go to the new file (marked), so the copying never has to look at them again
    target: ^os.File = pack.file
    at: i64 = pack.end
    if pack.compact_phase == 1 {
        target = pack.compact_file
        at = pack.compact_at
    }
    _, e := os.write_at(target, pack.scratch[:record_bytes], at)
    if e != nil {
        pack.failed += 1
        return
    }
    if !packSet(pack, key, at | (NEW_FILE if pack.compact_phase != 0 else 0)) {
        pack.failed += 1                               // the index is full or cannot be written; the record stays in the log and is found again at the next open of a disk index
        return
    }
    if pack.compact_phase == 1 { pack.compact_at += i64(record_bytes) } else { pack.end += i64(record_bytes) }
    pack.records += 1
    pack.saved += 1
}

// Compaction in steps, so a frame never stalls: Begin, then Step with a budget (slots of the index looked at) every frame until it says done. Lookups and saves keep working in
// between: records are copied into a new file and the index offsets move to it as they go (marked with NEW_FILE), saves go to the new file too. At the end the new file replaces the
// log and the marks are cleared in steps as well. The disk index header is invalid during a compaction (a crash then rebuilds the index from the log, which is still whole until
// the swap). `tempPath` of the log is the new file.
ChunkPackCompactBegin :: proc(pack: ^Pack) -> bool {
    if pack.file == nil || pack.compact_phase != 0 { return false }
    temp_buffer: [512]u8
    out, error := os.open(tempPath(temp_buffer[:], pack.path), {.Read, .Write, .Create, .Trunc})
    if error != nil { return false }
    head: [PACK_HEADER_BYTES]u8 = packHeader(pack.samples, pack.materials)
    if _, e := os.write_at(out, head[:], 0); e != nil {
        os.close(out)
        return false
    }
    if pack.index_file != nil {
        zero: [8]u8
        _, _ = os.write_at(pack.index_file, zero[:], 0)          // the magic word: the index is not trusted until the compaction ends
    }
    pack.compact_file = out
    pack.compact_at = PACK_HEADER_BYTES
    pack.compact_slot = 0
    pack.compact_phase = 1
    return true
}

@(private)
slotCount :: proc(pack: ^Pack) -> int {
    return pack.capacity if pack.index_file != nil else len(pack.entries)
}

@(private)
slotGet :: proc(pack: ^Pack, slot: int) -> (key: cs.Key, offset: i64, ok: bool) {
    if pack.index_file != nil { return bucketAt(pack, slot) }
    entry: PackEntry = pack.entries[slot]
    return entry.key, entry.offset if entry.used else 0, true
}

@(private)
slotSet :: proc(pack: ^Pack, slot: int, key: cs.Key, offset: i64) -> bool {
    if pack.index_file != nil { return writeBucket(pack, slot, key, offset) }
    pack.entries[slot].offset = offset
    return true
}

// Works on the compaction for up to `budget` slots of the index. `done` when it is over; `ok` false when a file failed (the compaction is dropped and the old log stays).
ChunkPackCompactStep :: proc(pack: ^Pack, budget: int) -> (done: bool, ok: bool) {
    if pack.compact_phase == 0 { return true, true }
    record_bytes: int = PackRecordBytes(pack.samples, pack.materials)
    slots: int = slotCount(pack)
    visited: int
    for pack.compact_slot < slots && visited < budget {
        slot: int = pack.compact_slot
        pack.compact_slot += 1
        visited += 1
        key, offset, readable := slotGet(pack, slot)
        if !readable {
            ChunkPackCompactAbort(pack)
            return false, false
        }
        if offset == 0 { continue }
        if pack.compact_phase == 2 {
            _ = slotSet(pack, slot, key, offset & ~NEW_FILE)
            continue
        }
        if offset & NEW_FILE != 0 { continue }                    // written since the compaction began: already in the new file
        n, e := os.read_at(pack.file, pack.scratch[:record_bytes], offset)
        if e != nil || n != record_bytes {
            ChunkPackCompactAbort(pack)
            return false, false
        }
        if _, we := os.write_at(pack.compact_file, pack.scratch[:record_bytes], pack.compact_at); we != nil {
            ChunkPackCompactAbort(pack)
            return false, false
        }
        _ = slotSet(pack, slot, key, pack.compact_at | NEW_FILE)
        pack.compact_at += i64(record_bytes)
    }
    if pack.compact_slot < slots { return false, true }
    if pack.compact_phase == 1 {
        // everything is in the new file: it becomes the log (a crash between the remove and the rename leaves the complete new file, which the next open finds)
        temp_buffer: [512]u8
        temp: string = tempPath(temp_buffer[:], pack.path)
        os.close(pack.compact_file)
        os.close(pack.file)
        pack.compact_file = nil
        pack.file = nil
        os.remove(pack.path)
        if os.rename(temp, pack.path) != nil {
            pack.compact_phase = 0
            return false, false
        }
        file, error := os.open(pack.path, {.Read, .Write})
        if error != nil {
            pack.compact_phase = 0
            return false, false
        }
        pack.file = file
        pack.end = pack.compact_at
        pack.compact_phase = 2
        pack.compact_slot = 0
        return false, true
    }
    pack.compact_phase = 0
    pack.records = pack.count
    if pack.index_file != nil { _ = diskHeader(pack) }
    return true, true
}

// Drops a compaction that has not swapped yet: the index goes back to the old log by a rebuild of the offsets that moved (disk: invalid header, so the next open rebuilds; memory:
// the entries are read from the log again).
ChunkPackCompactAbort :: proc(pack: ^Pack) {
    if pack.compact_phase != 1 { return }
    temp_buffer: [512]u8
    if pack.compact_file != nil { os.close(pack.compact_file) }
    os.remove(tempPath(temp_buffer[:], pack.path))
    pack.compact_file = nil
    pack.compact_phase = 0
    // records already moved or written point into the dropped file: read the log again
    for &entry in pack.entries { entry = {} }
    pack.count = 0
    if pack.index_file != nil {
        pack.capacity = max(pack.capacity, 8)
        _ = diskFormat(pack)
    }
    pack.records = 0
    size, _ := os.file_size(pack.file)
    _, _ = scanLog(pack, PACK_HEADER_BYTES, size)
}

// All of it at once (between frames, at a quit): Begin and Step until done.
ChunkPackCompact :: proc(pack: ^Pack) -> bool {
    if !ChunkPackCompactBegin(pack) { return false }
    for {
        done, ok := ChunkPackCompactStep(pack, 1 << 30)
        if !ok { return false }
        if done { return true }
    }
}

@(private)
tempPath :: proc(buffer: []u8, path: string) -> string {
    n: int = copy(buffer, path)
    n += copy(buffer[n:], ".tmp")
    return string(buffer[:n])
}

// Writes the header of a disk index (how far into the log it is current), so the next open reads little.
ChunkPackSync :: proc(pack: ^Pack) {
    if pack.index_file != nil { _ = diskHeader(pack) }
}

// Closes the files (a memory index stays in `entries`). Flush the store first.
ChunkPackClose :: proc(pack: ^Pack) {
    ChunkPackSync(pack)
    closeAll(pack)
}
