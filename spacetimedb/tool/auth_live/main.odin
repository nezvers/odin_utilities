package main

// A real person's ID token (Google, Discord, SpacetimeAuth ...) against a real local SpacetimeDB server and the `auth` example module:
//
//     odin run spacetimedb/tool/auth_live -- google|discord|spacetimeauth [--no-browser] [--file path] [--issuer url] [--port n] [--timeout seconds]
//
// The settings are the ones of openid_connect/providers/providers.local.txt. The tool starts a throw away server (in memory, port 3191), publishes module/example/auth (`odin run spacetimedb/tool/setup` builds it),
// logs you in at the provider (the browser flow, like openid_connect/tool/login), tells the module to trust only that issuer and your client id, connects with the ID token and shows what the module recorded.
// The server fetches the provider's discovery document and keys itself, over the internet: that is the part the tests with the mock provider cannot show. `--issuer` replaces the provider's address
// (a provider of your own, the mock of the tests). The work is in `run` (exit code, text through `say`) so that the tests below can drive it.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../.."
import oidc "../../../openid_connect"
import "core:sync"
import "core:testing"
import mock "../../../openid_connect/mock"

DEFAULT_PORT :: 3191

// Where the text goes: nil prints it as it happens (the address has to be seen before the tool waits), a test gives a builder
capture: ^strings.Builder

// Called every turn while the login waits (instead of a short sleep): a test plays the browser here
Idle: proc(login: ^oidc.Login)

// The login that is running, for the idle hooks of a test
current_login: ^oidc.Login

main :: proc() {
    os.exit(run(os.args[1:]))
}

say :: proc(text: string) {
    if capture != nil {
        strings.write_string(capture, text)
        strings.write_byte(capture, '\n')
    } else {
        fmt.println(text)
    }
}

failed :: proc(text: string, code: int = 1) -> int {
    if capture != nil {
        strings.write_string(capture, "error: ")
        strings.write_string(capture, text)
        strings.write_byte(capture, '\n')
    } else {
        fmt.eprintln(text)
    }
    return code
}

run :: proc(arguments: []string) -> int {
    name: string
    settings_path: string
    issuer: string
    open_browser: bool = true
    port: int = DEFAULT_PORT
    timeout: f64 = 300
    for i := 0; i < len(arguments); i += 1 {
        switch arguments[i] {
        case "--no-browser": open_browser = false
        case "--file":
            i += 1
            if i < len(arguments) { settings_path = arguments[i] }
        case "--issuer":
            i += 1
            if i < len(arguments) { issuer = arguments[i] }
        case "--port":
            i += 1
            if i < len(arguments) { port = number(arguments[i], DEFAULT_PORT) }
        case "--timeout":
            i += 1
            if i < len(arguments) { timeout = f64(number(arguments[i], 300)) }
        case: name = arguments[i]
        }
    }
    preset: oidc.Preset
    switch name {
    case "google": preset = .GOOGLE
    case "discord": preset = .DISCORD
    case "spacetimeauth": preset = .SPACETIMEAUTH
    case: return failed("usage: odin run spacetimedb/tool/auth_live -- google|discord|spacetimeauth [--no-browser] [--file path] [--issuer url] [--port n] [--timeout seconds]", 2)
    }
    path: string = settings_path if settings_path != "" else "openid_connect/providers/providers.local.txt"
    settings, read_error := os.read_entire_file(path, context.temp_allocator)
    if read_error != nil { return failed("no openid_connect/providers/providers.local.txt: see openid_connect/README.md (Getting a client id)", 2) }
    config: oidc.ClientConfig = oidc.ClientConfigRead(string(settings), name, oidc.PresetConfig(preset, ""))
    if issuer != "" { config.issuer = issuer }
    if config.client_id == "" || strings.has_prefix(config.client_id, "YOUR_") { return failed(fmt.tprintf("%s.client_id is not set", name), 2) }
    module_path: string = spacetimedb.FixturePath("auth-odin")
    if module_path == "" || !os.exists(spacetimedb.ServerCliPath()) { return failed("no server or no auth module: run `odin run spacetimedb/tool/setup`", 2) }
    module, module_error := os.read_entire_file(module_path, context.allocator)
    if module_error != nil { return failed("cannot read the module") }
    defer delete(module)

    root: string = fmt.tprintf("auth_live_server_%d", port)
    defer spacetimedb.ServerRemove(root)
    server: ^spacetimedb.Server = new(spacetimedb.Server)
    defer free(server)
    if !spacetimedb.ServerStart(server, {root = root, port = port, in_memory = true}) { return failed("the server does not start") }
    defer spacetimedb.ServerStop(server)
    say(fmt.tprintf("server up on port %d", port))

    response := make([]u8, 16384)
    defer delete(response)
    _, owner_token, made := spacetimedb.IdentityCreate(server.endpoint, response)
    if !made { return failed("no identity for the owner") }
    owner: string = strings.clone(owner_token, context.temp_allocator)
    published := spacetimedb.DatabasePublish(server.endpoint, "auth", module, owner, response)
    if !published.ok || published.status != 200 { return failed(fmt.tprintf("publish: %d %s", published.status, string(published.body))) }
    say("module published")

    // the login of the person at the provider
    login: ^oidc.Login = new(oidc.Login)
    defer free(login)
    current_login = login
    defer current_login = nil
    if !oidc.LoginBegin(login, config) { return failed(fmt.tprintf("login: %s", oidc.LoginError(login))) }
    // the address is always printed: a browser that starts cold takes seconds, or opens somewhere else
    say(fmt.tprintf("open this address in a browser:\n%s", oidc.LoginUrl(login)))
    if open_browser && oidc.LoginOpenBrowser(login) { say("the browser was asked to open it") }
    started: time.Tick = time.tick_now()
    for oidc.LoginPoll(login) == .WAITING {
        if time.duration_seconds(time.tick_since(started)) > timeout { return failed("no answer in time") }
        if Idle != nil { Idle(login) } else { time.sleep(50 * time.Millisecond) }
    }
    if login.state != .DONE { return failed(fmt.tprintf("login failed: %s", oidc.LoginError(login))) }
    say(fmt.tprintf("login ok: %s, subject %s", login.claims.issuer, login.claims.subject))
    session: ^spacetimedb.AuthSession = new(spacetimedb.AuthSession)
    defer free(session)
    if !spacetimedb.AuthSessionFrom(session, login) { return failed("the session does not fit") }
    token: string = spacetimedb.AuthToken(session)

    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    receive := make([]u8, 1 << 16)
    message := make([]u8, 1 << 16)
    defer { delete(receive); delete(message) }
    connection: ^spacetimedb.Connection = new(spacetimedb.Connection)
    defer free(connection)

    // the owner says who is trusted: this issuer and this client id
    if !spacetimedb.ConnectionOpen(connection, {endpoint = server.endpoint, database = "auth", token = owner}, receive, message) { return failed(connection.error) }
    if _, greeted := spacetimedb.ConnectionWait(connection, isInitial, nil, allocator); !greeted { return failed("the owner is not greeted") }
    arguments_storage: [512]u8
    writer: spacetimedb.Writer = spacetimedb.WriterMake(arguments_storage[:])
    spacetimedb.WriteString(&writer, login.claims.issuer)
    spacetimedb.WriteString(&writer, config.client_id)
    request: u32 = spacetimedb.ConnectionCallReducer(connection, "set_policy", spacetimedb.WriterBytes(&writer))
    result, got := spacetimedb.ConnectionWait(connection, isResult, nil, allocator)
    reducer_result, is_result := result.(spacetimedb.ReducerResult)
    if !got || !is_result || reducer_result.request_id != request || reducer_result.outcome != .OK { return failed("the policy was not set") }
    spacetimedb.ConnectionClose(connection)
    say(fmt.tprintf("the module trusts only %s with audience %s", login.claims.issuer, config.client_id[:min(8, len(config.client_id))]))

    // anonymous: turned away
    anonymous: ^spacetimedb.Connection = new(spacetimedb.Connection)
    defer free(anonymous)
    refused: bool = !spacetimedb.ConnectionOpen(anonymous, {endpoint = server.endpoint, database = "auth"}, receive, message)
    if !refused {
        _, anonymous_greeted := spacetimedb.ConnectionWait(anonymous, isInitial, nil, allocator)
        refused = !anonymous_greeted
        spacetimedb.ConnectionClose(anonymous)
    }
    say(fmt.tprintf("an anonymous player is refused: %v", refused))

    // the person, with the real ID token of the provider
    player: ^spacetimedb.Connection = new(spacetimedb.Connection)
    defer free(player)
    player_receive := make([]u8, 1 << 16)
    player_message := make([]u8, 1 << 16)
    defer { delete(player_receive); delete(player_message) }
    opened: bool = spacetimedb.ConnectionOpen(player, {endpoint = server.endpoint, database = "auth", token = token, refresh = spacetimedb.AuthRefresh, refresh_user = session}, player_receive, player_message)
    if !opened { return failed(fmt.tprintf("the server did not accept the ID token: %s", player.error)) }
    defer spacetimedb.ConnectionClose(player)
    greeting, greeted := spacetimedb.ConnectionWait(player, isInitial, nil, allocator)
    initial, is_initial := greeting.(spacetimedb.InitialConnection)
    if !greeted || !is_initial { return failed("the server did not accept the ID token (no greeting)") }
    hex: [64]u8
    say(fmt.tprintf("let in, identity %s", spacetimedb.IdentityHex(initial.identity, hex[:])))
    // the identity computed here, without the server, has to be the one the server made from the same token
    computed: spacetimedb.Identity = spacetimedb.IdentityFromClaims(login.claims.issuer, login.claims.subject)
    if computed != initial.identity {
        return failed(fmt.tprintf("the identity computed from issuer and subject differs from the server's: %s", spacetimedb.IdentityHex(computed, hex[:])))
    }
    say("the identity computed from issuer and subject (blake3) is the server's")
    sql := spacetimedb.DatabaseSql(server.endpoint, "auth", "SELECT * FROM login", token, response)
    say(fmt.tprintf("the module recorded (email hidden):\n%s", hideEmail(string(sql.body))))
    return 0
}

number :: proc(text: string, fallback: int) -> int {
    value: int
    for c in text {
        if c < '0' || c > '9' { return fallback }
        value = value * 10 + int(c - '0')
    }
    return value if value > 0 else fallback
}

isInitial :: proc(message: spacetimedb.ServerMessage, user: rawptr) -> bool {
    _, initial := message.(spacetimedb.InitialConnection)
    return initial
}

isResult :: proc(message: spacetimedb.ServerMessage, user: rawptr) -> bool {
    _, is_result := message.(spacetimedb.ReducerResult)
    return is_result
}

// The table is printed for the person who ran the tool, but it may end up in a pasted report: the address is replaced
hideEmail :: proc(text: string) -> string {
    at: int = strings.index_byte(text, '@')
    if at < 0 { return text }
    start: int = at
    for start > 0 && text[start - 1] != '"' { start -= 1 }
    end: int = at
    for end < len(text) && text[end] != '"' { end += 1 }
    return strings.concatenate({text[:start], "<email>", text[end:]}, context.temp_allocator)
}

// ============================================================ tests

// The tool against a real local SpacetimeDB server, the `auth` module and the mock provider: `run` as a person would run it, with the browser played by an idle hook. The server fetches the discovery
// document and the keys of the mock itself, so the provider has to be stepped while the server and the client wait. Skipped (and said) without the server and the module: `odin run spacetimedb/tool/setup`.
// The tests set globals of the tool and of the libraries: they take a lock.

@(private = "file")
tests_lock: sync.Mutex

@(private = "file")
Player :: struct {
    provider: ^mock.Provider,
    play: bool,
    played: bool,
}

@(private = "file")
player: Player

// The waits of the clients (HTTP of oidc, the stream of spacetimedb) step the provider, and the login of the tool
@(private = "file")
stepIdle :: proc(user: rawptr) {
    mock.Step(player.provider)
    if current_login != nil && current_login.state == .WAITING && !current_login.busy { oidc.LoginPoll(current_login) }
}

@(private = "file")
idle :: proc(login: ^oidc.Login) {
    mock.Step(player.provider)
    if player.play && !player.played && oidc.LoginUrl(login) != "" {
        player.played = true
        buffer := make([]u8, 4096)
        callback := make([]u8, 4096)
        defer { delete(buffer); delete(callback) }
        first, ok := oidc.Request(oidc.LoginUrl(login), "GET", nil, nil, buffer)
        if !ok || first.location == "" { return }
        location: string = strings.clone(first.location, context.temp_allocator)
        _, _ = oidc.Request(location, "GET", nil, nil, callback)
    }
}

@(private = "file")
available :: proc() -> bool {
    if spacetimedb.FixturePath("auth-odin") == "" || !os.exists(spacetimedb.ServerCliPath()) {
        fmt.println("[auth_live] no server or no auth module: run `odin run spacetimedb/tool/setup`")
        return false
    }
    return true
}

@(private = "file")
runTool :: proc(options: mock.Options, fault: mock.Fault, port: int, extra: []string, play: bool, output: ^strings.Builder) -> int {
    provider := new(mock.Provider)
    defer free(provider)
    if !mock.Start(provider, options) { return -1 }
    defer mock.Stop(provider)
    provider.fault = fault
    player = {provider = provider, play = play}
    oidc.HttpIdle, oidc.HttpIdleUser = stepIdle, nil
    spacetimedb.StreamIdle, spacetimedb.StreamIdleUser = stepIdle, nil
    Idle = idle
    capture = output
    defer {
        oidc.HttpIdle, oidc.HttpIdleUser = nil, nil
        spacetimedb.StreamIdle, spacetimedb.StreamIdleUser = nil, nil
        Idle, capture = nil, nil
    }
    file: string = fmt.tprintf("auth_live_test_%d.txt", port)
    _ = os.write_entire_file(file, fmt.tprintf("google.client_id = %s\n", options.client_id))
    defer _ = os.remove(file)
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, "google", "--no-browser", "--file", file, "--issuer", mock.Issuer(provider), "--port", fmt.tprintf("%d", port), "--timeout", "20")
    append(&arguments, ..extra)
    return run(arguments[:])
}

@(test)
test_a_person_with_a_token_of_the_provider_gets_into_the_module :: proc(t: ^testing.T) {
    if !available() { return }
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .ES256, client_id = "game", subject = "user-1", email = "a@b.c"}, .NONE, 3252, nil, true, &output)
    text: string = strings.to_string(output)
    testing.expectf(t, code == 0, "exit code %d: %s", code, text)
    for part in ([]string{"server up on port 3252", "module published", "open this address in a browser:", "login ok: http://127.0.0.1:", ", subject user-1", "the module trusts only http://127.0.0.1:",
        "an anonymous player is refused: true", "let in, identity ", "the module recorded (email hidden):", "user-1", "game", "<email>"}) {
        testing.expectf(t, strings.contains(text, part), "the output has %q: %s", part, text)
    }
    testing.expect(t, !strings.contains(text, "a@b.c"), "the email address is hidden")
    testing.expect(t, !strings.contains(text, "eyJ"), "no token in the output")
    // the throw away server is gone and its folder removed
    testing.expect(t, !spacetimedb.ServerPing({host = "127.0.0.1", port = 3252}), "the server was stopped")
    testing.expect(t, !os.exists("auth_live_server_3192"), "its folder was removed")
}

@(test)
test_a_token_for_another_application_never_reaches_the_server :: proc(t: ^testing.T) {
    if !available() { return }
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .RS256, client_id = "game", subject = "user-1"}, .WRONG_AUDIENCE, 3253, nil, true, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 1)
    testing.expectf(t, strings.contains(text, "login failed"), "the login is refused by the client: %s", text)
    testing.expect(t, !strings.contains(text, "let in"), "nobody is let in")
    testing.expect(t, !spacetimedb.ServerPing({host = "127.0.0.1", port = 3253}), "the server was stopped also after a failure")
}

@(test)
test_a_login_nobody_answers_ends_and_stops_the_server :: proc(t: ^testing.T) {
    if !available() { return }
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .ES256, client_id = "game", subject = "user-1"}, .NONE, 3254, {"--timeout", "1"}, false, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 1)
    testing.expectf(t, strings.contains(text, "no answer in time"), "the wait ended: %s", text)
    testing.expect(t, !spacetimedb.ServerPing({host = "127.0.0.1", port = 3254}), "the server was stopped")
}

@(test)
test_usage_and_settings_errors_end_with_code_2 :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    capture = &output
    defer capture = nil
    _ = os.write_entire_file("auth_live_test_placeholder.txt", "google.client_id = YOUR_ID.apps.googleusercontent.com\n")
    defer _ = os.remove("auth_live_test_placeholder.txt")

    testing.expect_value(t, run({}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "usage"))
    strings.builder_reset(&output)
    testing.expect_value(t, run({"github"}), 2)       // GitHub has no ID token: this tool is for the OpenID Connect providers
    testing.expect(t, strings.contains(strings.to_string(output), "usage"))
    strings.builder_reset(&output)
    testing.expect_value(t, run({"google", "--file", "auth_live_test_does_not_exist.txt"}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "providers.local.txt"))
    strings.builder_reset(&output)
    testing.expect_value(t, run({"google", "--file", "auth_live_test_placeholder.txt"}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "google.client_id is not set"))
}

@(test)
test_the_email_is_hidden_and_the_rest_is_kept :: proc(t: ^testing.T) {
    testing.expect_value(t, hideEmail(`[["x","a@b.c","y"]]`), `[["x","<email>","y"]]`)
    testing.expect_value(t, hideEmail(`no address here`), `no address here`)
    testing.expect_value(t, hideEmail(`"first.last+tag@example.com"`), `"<email>"`)
    testing.expect_value(t, hideEmail(``), ``)
}

@(test)
test_numbers_of_the_arguments :: proc(t: ^testing.T) {
    testing.expect_value(t, number("3252", 1), 3252)
    testing.expect_value(t, number("31x2", 7), 7)
    testing.expect_value(t, number("", 7), 7)
    testing.expect_value(t, number("0", 7), 7)
}
