// The connections of a lobby as Godot values: shared by `SpacetimeDBLobby` and the classes of games that are built on a lobby (the arena example).
package connections

import "core:strings"
import p2p "../../../peer_to_peer"
import ge "../.."
import "../../../spacetimedb/session"

@(private, rodata)
PATH_NAMES := [p2p.PeerPath]string{.NONE = "none", .LAN = "lan", .DIRECT = "direct", .RELAY = "relay", .MAILBOX = "mailbox"}

// An Array of Dictionaries {name, path ("lan", "direct" or "relay"), ping (ms, -1 until measured)}, in temp memory
ConnectionsValue :: proc(lobby: ^session.Lobby) -> ge.Value {
    found: [32]session.Connection
    list: []session.Connection = session.LobbyConnections(lobby, found[:])
    items: []ge.Value = make([]ge.Value, len(list), context.temp_allocator)
    keys: []ge.Value = make([]ge.Value, 3, context.temp_allocator)
    keys[0], keys[1], keys[2] = ge.ValueText("name"), ge.ValueText("path"), ge.ValueText("ping")
    for connection, i in list {
        values: []ge.Value = make([]ge.Value, 3, context.temp_allocator)
        values[0] = ge.ValueText(strings.clone(connection.name, context.temp_allocator))
        values[1] = ge.ValueText(PATH_NAMES[connection.path])
        values[2] = ge.ValueInt(i64(connection.ping_ms))
        items[i] = {kind = .DICTIONARY, keys = keys, items = values}
    }
    return {kind = .ARRAY, items = items}
}
