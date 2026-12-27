package spacetimedb

// The REST side of a SpacetimeDB server (spacetimedb/SpacetimeDB/docs/docs/00300-resources/00200-http-api): make an identity, publish and delete a database, run SQL, call a reducer, read the log.
// Every call is one HttpRequest into a buffer of the caller; the answers are JSON, read by `JsonString` (the value of a key of an object, no allocation). A token is a bearer token: the
// `token` of `IdentityCreate` identifies the same client again and owns what it publishes.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// The value of the string `key` in a JSON text (the first object that has it): `ok` false when there is none. No unescaping: the values of these answers (identities, tokens, names, ops)
// have no escapes.
JsonString :: proc(json: string, key: string) -> (value: string, ok: bool) {
    pattern: string = fmt.tprintf("\"%s\"", key)
    at: int = strings.index(json, pattern)
    for at >= 0 {
        rest: string = json[at + len(pattern):]
        rest = strings.trim_left_space(rest)
        if len(rest) > 0 && rest[0] == ':' {
            rest = strings.trim_left_space(rest[1:])
            if len(rest) > 0 && rest[0] == '"' {
                end: int = strings.index_byte(rest[1:], '"')
                if end >= 0 { return rest[1:1 + end], true }
            }
            return "", false
        }
        next: int = strings.index(json[at + len(pattern):], pattern)
        if next < 0 { break }
        at += len(pattern) + next
    }
    return "", false
}

// A new identity and its token (`POST /v1/identity`): both are views into `response`
IdentityCreate :: proc(endpoint: Endpoint, response: []u8) -> (identity: string, token: string, ok: bool) {
    result: HttpResult = HttpRequest(endpoint, .POST, "/v1/identity", nil, nil, response)
    if !result.ok || result.status != 200 { return }
    json: string = string(result.body)
    identity = JsonString(json, "identity") or_return
    token = JsonString(json, "token") or_return
    return identity, token, true
}

@(private)
bearer :: proc(token: string) -> [1]HttpHeader {
    return {{"Authorization", fmt.tprintf("Bearer %s", token)}}
}

// Publishes the module (the bytes of a .wasm) under `name`, a new database or an update of the one that has the name (`PUT /v1/database/<name>`); `clear` deletes the data of an existing one.
// The answer is JSON (`JsonString(body, "database_identity")`, "op").
// The server refuses an update that breaks the clients of the database (a view that gets a key, a column that changes); `break_clients` allows it and keeps the data: it asks first
// (`POST /v1/database/<name>/pre_publish`, the answer lands in `response` too) for the token that the publish then carries.
DatabasePublish :: proc(endpoint: Endpoint, name: string, module: []u8, token: string, response: []u8, clear: bool = false, break_clients: bool = false) -> HttpResult {
    headers: [2]HttpHeader = {{"Content-Type", "application/octet-stream"}, bearer(token)[0]}
    path: string = fmt.tprintf("/v1/database/%s%s", name, "?clear=true" if clear else "")
    if break_clients && !clear {
        asked: HttpResult = HttpRequest(endpoint, .POST, fmt.tprintf("/v1/database/%s/pre_publish", name), headers[:], module, response)
        if !asked.ok { return asked }
        if asked.status != 404 {            // 404: there is no database yet, so nothing to break
            if asked.status != 200 { return asked }
            // no token: the change needs more than this can do, and the publish says what
            if migration, found := JsonString(string(asked.body), "token"); found { path = fmt.tprintf("/v1/database/%s?policy=BreakClients&token=%s", name, migration) }
        }
    }
    return HttpRequest(endpoint, .PUT, path, headers[:], module, response)
}

DatabaseDelete :: proc(endpoint: Endpoint, name: string, token: string, response: []u8) -> HttpResult {
    headers: [1]HttpHeader = bearer(token)
    return HttpRequest(endpoint, .DELETE, fmt.tprintf("/v1/database/%s", name), headers[:], nil, response)
}

// The schema of a database as JSON (`GET /v1/database/<name>/schema?version=9`: the tables with their columns, the reducers with their arguments). Version 10 is another layout of the same,
// which the generator needs for the keys of views only.
DatabaseSchema :: proc(endpoint: Endpoint, name: string, token: string, response: []u8, version: int = 9) -> HttpResult {
    headers: [1]HttpHeader = bearer(token)
    return HttpRequest(endpoint, .GET, fmt.tprintf("/v1/database/%s/schema?version=%d", name, version), headers[:], nil, response)
}

// A SQL query (`POST /v1/database/<name>/sql`): the answer is JSON, an array with a result for each statement (its `schema` and its `rows`)
DatabaseSql :: proc(endpoint: Endpoint, name: string, query: string, token: string, response: []u8) -> HttpResult {
    headers: [1]HttpHeader = bearer(token)
    return HttpRequest(endpoint, .POST, fmt.tprintf("/v1/database/%s/sql", name), headers[:], transmute([]u8)query, response)
}

// A reducer by HTTP (`POST /v1/database/<name>/call/<reducer>`): the arguments are a JSON array (`["Ada"]`). For a client that is not connected; a connected one calls with ConnectionCallReducer.
DatabaseCall :: proc(endpoint: Endpoint, name: string, reducer: string, json_arguments: string, token: string, response: []u8) -> HttpResult {
    headers: [2]HttpHeader = {{"Content-Type", "application/json"}, bearer(token)[0]}
    return HttpRequest(endpoint, .POST, fmt.tprintf("/v1/database/%s/call/%s", name, reducer), headers[:], transmute([]u8)json_arguments, response)
}

// The last lines of the log of a database (`GET /v1/database/<name>/logs?num_lines=<n>`): what its module wrote with `log`
DatabaseLogs :: proc(endpoint: Endpoint, name: string, lines: int, token: string, response: []u8) -> HttpResult {
    headers: [1]HttpHeader = bearer(token)
    return HttpRequest(endpoint, .GET, fmt.tprintf("/v1/database/%s/logs?num_lines=%d", name, lines), headers[:], nil, response)
}

// A short-lived token for an untrusted place (a URL, a page): `POST /v1/identity/websocket-token` with the token of the identity. Returned as a view into `response`. Tokens that another issuer
// made (OIDC: SpacetimeAuth, any provider the module trusts) are used the same way as the ones of `IdentityCreate`: as the `token` of `ConnectionConfig` and of every call here.
IdentityWebsocketToken :: proc(endpoint: Endpoint, token: string, response: []u8) -> (short_lived: string, ok: bool) {
    headers: [1]HttpHeader = bearer(token)
    result: HttpResult = HttpRequest(endpoint, .POST, "/v1/identity/websocket-token", headers[:], nil, response)
    if !result.ok || result.status != 200 { return "", false }
    return JsonString(string(result.body), "token")
}

// The databases an identity owns (`GET /v1/identity/<identity>/databases`): JSON `{"identities": [...]}`, the body of the result
IdentityDatabases :: proc(endpoint: Endpoint, identity_hex: string, response: []u8) -> HttpResult {
    return HttpRequest(endpoint, .GET, fmt.tprintf("/v1/identity/%s/databases", identity_hex), nil, nil, response)
}

// Does the server accept this identity with this token (`GET /v1/identity/<identity>/verify`): 204 yes, 400 the token is not that identity's
IdentityVerify :: proc(endpoint: Endpoint, identity_hex: string, token: string, response: []u8) -> bool {
    headers: [1]HttpHeader = bearer(token)
    result: HttpResult = HttpRequest(endpoint, .GET, fmt.tprintf("/v1/identity/%s/verify", identity_hex), headers[:], nil, response)
    return result.ok && result.status == 204
}

// The public key (PEM) that the server verifies tokens with: for a module or service that checks a token itself
IdentityPublicKey :: proc(endpoint: Endpoint, response: []u8) -> (pem: string, ok: bool) {
    result: HttpResult = HttpRequest(endpoint, .GET, "/v1/identity/public-key", nil, nil, response)
    if !result.ok || result.status != 200 { return "", false }
    return string(result.body), true
}

// ============================================================ tests

@(test)
test_a_json_string_is_found_by_its_key :: proc(t: ^testing.T) {
    json: string = `{"identity": "abc", "token":"x.y.z", "n": 3}`
    value, ok := JsonString(json, "token")
    testing.expect(t, ok && value == "x.y.z")
    value, ok = JsonString(json, "identity")
    testing.expect(t, ok && value == "abc")
    _, missing := JsonString(json, "n")
    testing.expect(t, !missing, "a number is not a string")
    _, absent := JsonString(json, "other")
    testing.expect(t, !absent)
    value, ok = JsonString(`{"Success":{"database_identity":"d1","op":"created"}}`, "op")
    testing.expect(t, ok && value == "created")
}

// ---- a session of our own: the server, a module, two clients ---------------------------------------------------------------------------------------------------------

@(test)
test_a_publish_may_break_clients_when_asked_to :: proc(t: ^testing.T) {
    if !os.exists(ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "spacetimedb_test_server_rekeyed"
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = PORT_FREE, in_memory = true}), "the server starts")
    defer ServerStop(&server)
    response: [8192]u8
    _, token_view, made := IdentityCreate(server.endpoint, response[:])
    testing.expect(t, made)
    token: string = fmt.tprintf("%s", token_view)

    modules: [2][]u8
    out: string = "spacetimedb_test_rekeyed.wasm"
    defer os.remove(out)
    for define, i in ([2]string{"-define:KEYED=false", "-define:KEYED=true"}) {
        testing.expect(t, BuildModule(#directory + "fixtures/rekeyed-odin", out, {define}))
        read_error: os.Error
        modules[i], read_error = os.read_entire_file(out, context.temp_allocator)
        testing.expect(t, read_error == nil)
    }
    // a new database: nothing to ask
    published: HttpResult = DatabasePublish(server.endpoint, "rekeyed", modules[0], token, response[:], break_clients = true)
    testing.expectf(t, published.status == 200, "a new database: %d %s", published.status, string(published.body))
    inserted: HttpResult = DatabaseSql(server.endpoint, "rekeyed", "INSERT INTO entry (id) VALUES (4242)", token, response[:])
    testing.expectf(t, inserted.status == 200, "insert: %d %s", inserted.status, string(inserted.body))
    // the key breaks clients: refused unless asked for
    published = DatabasePublish(server.endpoint, "rekeyed", modules[1], token, response[:])
    testing.expectf(t, published.status != 200 && strings.contains(string(published.body), "client-breaking"), "without break_clients: %d %s", published.status, string(published.body))
    published = DatabasePublish(server.endpoint, "rekeyed", modules[1], token, response[:], break_clients = true)
    testing.expectf(t, published.status == 200 && strings.contains(string(published.body), "updated"), "with break_clients: %d %s", published.status, string(published.body))
    kept: HttpResult = DatabaseSql(server.endpoint, "rekeyed", "SELECT * FROM entry", token, response[:])
    testing.expectf(t, kept.status == 200 && strings.contains(string(kept.body), "4242"), "the data is still there: %d %s", kept.status, string(kept.body))
}
