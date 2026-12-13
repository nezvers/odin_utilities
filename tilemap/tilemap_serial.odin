package tilemap

// Binary save and load of tilemaps, tile atlases and tilesets, as chunks of a serial file (see ../binary_serialization).
// A level can hold several tilemaps (layers), each with a name. Loading fills buffers the user provides, nothing allocates,
// and bad data (too big, inconsistent) is refused before anything is written to them.

import serial "../binary_serialization"

TAG_TILEMAP :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('T', 'M', 'A', 'P') }
TAG_TILE_ATLAS :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('T', 'A', 'T', 'L') }
TAG_TILESET :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('T', 'S', 'E', 'T') }

TILEMAP_CHUNK_VERSION :: u16(1)
TILE_ATLAS_CHUNK_VERSION :: u16(1)
TILESET_CHUNK_VERSION :: u16(1)

// Most cells and most tiles per set that a file may claim, so bad data cannot ask for an absurd amount
SERIAL_MAX_CELLS :: 1 << 24
SERIAL_MAX_TILES :: 1 << 16

// ---------------------------------------------------------------- Tilemap

// One chunk: name, position, size, tile size and the cells, run length encoded (maps are mostly repeats)
TilemapSerialWrite :: proc(writer: ^serial.Writer, tilemap: ^Tilemap, name: string) {
    cells: int = int(tilemap.size.x) * int(tilemap.size.y)
    assert(tilemap.size.x >= 0 && tilemap.size.y >= 0 && cells <= len(tilemap.grid))
    serial.ChunkBegin(writer, TAG_TILEMAP(), TILEMAP_CHUNK_VERSION)
    serial.WriteString(writer, name)
    serial.WriteI32(writer, tilemap.position.x)
    serial.WriteI32(writer, tilemap.position.y)
    serial.WriteI32(writer, tilemap.size.x)
    serial.WriteI32(writer, tilemap.size.y)
    serial.WriteI32(writer, tilemap.tile_size.x)
    serial.WriteI32(writer, tilemap.tile_size.y)
    serial.RleWrite(writer, tilemap.grid[:cells])
    serial.ChunkEnd(writer)
}

// The cells of one tilemap chunk are not decoded yet: this reads its header, so the caller can size the buffer
TilemapSerialInfo :: struct {
    name: string,
    position: vec2i,
    size: vec2i,
    tile_size: vec2i,
}

@(private)
TilemapSerialHeader :: proc(payload: ^serial.Reader) -> (info: TilemapSerialInfo, ok: bool) {
    info.name = serial.ReadString(payload)
    info.position = {serial.ReadI32(payload), serial.ReadI32(payload)}
    info.size = {serial.ReadI32(payload), serial.ReadI32(payload)}
    info.tile_size = {serial.ReadI32(payload), serial.ReadI32(payload)}
    if !serial.ReaderOk(payload) { return }
    if info.size.x < 0 || info.size.y < 0 || i64(info.size.x) * i64(info.size.y) > SERIAL_MAX_CELLS { return }
    return info, true
}

// The nth tilemap chunk of the file (0 is the first): its name and size, to size the buffer
TilemapSerialPeek :: proc(file: serial.Reader, index: int) -> (info: TilemapSerialInfo, ok: bool) {
    payload := TilemapChunk(file, index) or_return
    return TilemapSerialHeader(&payload)
}

@(private)
TilemapChunk :: proc(file: serial.Reader, index: int) -> (payload: serial.Reader, ok: bool) {
    scan: serial.Reader = file
    found: int
    for {
        tag, version, chunk, next_ok := serial.ChunkNext(&scan)
        if !next_ok { return }
        if tag != TAG_TILEMAP() || version > TILEMAP_CHUNK_VERSION { continue }
        if found == index { return chunk, true }
        found += 1
    }
}

// How many tilemaps the file has
TilemapSerialCount :: proc(file: serial.Reader) -> int {
    return serial.ChunkCount(file, TAG_TILEMAP())
}

// Load the nth tilemap into `buffer`, which has to hold width * height cells. Nothing is written to it when the data is bad.
TilemapSerialRead :: proc(file: serial.Reader, index: int, buffer: []TileID) -> (tilemap: Tilemap, ok: bool) {
    payload := TilemapChunk(file, index) or_return
    info := TilemapSerialHeader(&payload) or_return
    cells: int = int(info.size.x) * int(info.size.y)
    if cells > len(buffer) { return }
    if !serial.RleRead(&payload, buffer[:cells]) { return }
    return TilemapInit(info.position, info.size, info.tile_size, buffer), true
}

// By the name that was saved with it
TilemapSerialReadNamed :: proc(file: serial.Reader, name: string, buffer: []TileID) -> (tilemap: Tilemap, ok: bool) {
    for index in 0 ..< TilemapSerialCount(file) {
        info, info_ok := TilemapSerialPeek(file, index)
        if info_ok && info.name == name {
            return TilemapSerialRead(file, index, buffer)
        }
    }
    return
}

// ---------------------------------------------------------------- Tile atlas

TileAtlasSerialWrite :: proc(writer: ^serial.Writer, atlas: ^TileAtlas) {
    serial.ChunkBegin(writer, TAG_TILE_ATLAS(), TILE_ATLAS_CHUNK_VERSION)
    serial.WriteF32(writer, atlas.tile_size.x)
    serial.WriteF32(writer, atlas.tile_size.y)
    serial.WriteU32(writer, atlas.length)
    for i in 0 ..< int(atlas.length) {
        serial.WriteF32(writer, atlas.data[i].x)
        serial.WriteF32(writer, atlas.data[i].y)
    }
    serial.ChunkEnd(writer)
}

// Load the atlas into `buffer` (its length is the capacity of the atlas)
TileAtlasSerialRead :: proc(file: serial.Reader, buffer: []vec2f) -> (atlas: TileAtlas, ok: bool) {
    version, payload, found := serial.ChunkFind(file, TAG_TILE_ATLAS())
    if !found || version > TILE_ATLAS_CHUNK_VERSION { return }
    tile_size: vec2f = {serial.ReadF32(&payload), serial.ReadF32(&payload)}
    count: int = serial.ReadCount(&payload, SERIAL_MAX_TILES, 8)
    if !serial.ReaderOk(&payload) || count > len(buffer) { return }
    TileAtlasInit(&atlas, tile_size, buffer)
    for i in 0 ..< count {
        buffer[i] = {serial.ReadF32(&payload), serial.ReadF32(&payload)}
    }
    atlas.length = u32(count)
    return atlas, serial.ReaderOk(&payload)
}

// ---------------------------------------------------------------- Tileset

TilesetSerialWrite :: proc(writer: ^serial.Writer, tileset: ^Tileset) {
    serial.ChunkBegin(writer, TAG_TILESET(), TILESET_CHUNK_VERSION)
    serial.WriteU32(writer, tileset.random_seed)
    serial.WriteU32(writer, tileset.length)
    for i in 0 ..< int(tileset.length) {
        tile: ^Tile = &tileset.data[i]
        serial.WriteU32(writer, tile.length)
        serial.WriteBytes(writer, tile.data[:tile.length])
    }
    serial.ChunkEnd(writer)
}

// Load the tileset: `tiles` holds the tiles, `ids` holds the alternative ids of all of them (each tile gets the part it needs).
// `spare_per_tile` leaves room in every tile to append alternatives later (the editor does).
TilesetSerialRead :: proc(file: serial.Reader, tiles: []Tile, ids: []TileID, spare_per_tile: u32 = 0) -> (tileset: Tileset, ok: bool) {
    version, payload, found := serial.ChunkFind(file, TAG_TILESET())
    if !found || version > TILESET_CHUNK_VERSION { return }
    seed: u32 = serial.ReadU32(&payload)
    count: int = serial.ReadCount(&payload, SERIAL_MAX_TILES, 4)
    if !serial.ReaderOk(&payload) || count > len(tiles) { return }

    TilesetInit(&tileset, tiles, 0)
    tileset.random_seed = seed
    used: int
    for _ in 0 ..< count {
        length: int = serial.ReadCount(&payload, SERIAL_MAX_TILES)
        room: int = length + int(spare_per_tile)
        if !serial.ReaderOk(&payload) || used + room > len(ids) { return }
        bytes: []byte = serial.ReadBytes(&payload, length)
        if !serial.ReaderOk(&payload) { return }
        tile: Tile
        TileInit(&tile, ids[used:used + room], u32(length))
        for value, j in bytes { tile.data[j] = value }
        TilesetAppend(&tileset, tile)
        used += room
    }
    return tileset, serial.ReaderOk(&payload)
}
