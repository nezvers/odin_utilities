#+build !js
package spacetimedb

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// What is wrong with a module in Odin is said by the publish that it fails

@(test)
test_a_flawed_module_is_refused_with_what_is_wrong :: proc(t: ^testing.T) {
    if !os.exists(ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "spacetimedb_test_server_flawed"
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = PORT_FREE, in_memory = true}), "the server starts")
    defer ServerStop(&server)
    response: [8192]u8
    _, token_view, made := IdentityCreate(server.endpoint, response[:])
    testing.expect(t, made)
    token: string = fmt.tprintf("%s", token_view)

    flaws: [4][2]string = {
        {"word", "table `misspelled`: field `id` cannot have `kye` in its st tag"},
        {"type", "`Uncountable.steps`: a field of this type cannot be a column"},
        {"column", "table `point`: a key, index, auto increment or schedule names a column that the table does not have"},
        {"key", "view `units`: its rows have no column `name`"},
    }
    out: string = "spacetimedb_test_flawed.wasm"
    defer os.remove(out)
    for flaw in flaws {
        testing.expectf(t, BuildModule(#directory + "fixtures/flawed-odin", out, {fmt.tprintf("-define:FLAW=%s", flaw[0])}), "the flawed module %s builds", flaw[0])
        module, read_error := os.read_entire_file(out, context.temp_allocator)
        testing.expect(t, read_error == nil)
        published: HttpResult = DatabasePublish(server.endpoint, "flawed", module, token, response[:])
        testing.expectf(t, published.status != 200 && strings.contains(string(published.body), flaw[1]), "%s: %d %s", flaw[0], published.status, string(published.body))
    }
}
