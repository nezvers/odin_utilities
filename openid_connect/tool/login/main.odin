package main

// A whole login against a real provider, to try the settings of openid_connect/providers/providers.local.txt:
//
//     odin run openid_connect/tool/login -- discord|google|github|spacetimeauth [--no-browser] [--device] [--revoke] [--verbose] [--file path] [--timeout seconds] [--issuer url]
//
// Discord, Google, SpacetimeAuth: the browser flow (a page opens, you log in, the browser comes back to 127.0.0.1) and the claims of the verified ID token are printed. GitHub: the device flow (a code is
// printed, you type it at github.com/login/device) and the user from api.github.com. Tokens are never printed, and nothing is stored.
// `--issuer` replaces the provider's address (a provider of your own, or the mock of the tests); for github it names a server with the GitHub style endpoints /device, /token and /userinfo.
// The work is in `run` (returns the exit code, writes through `say`) so that the tests below can drive it against the mock provider.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import oidc "../.."
import "core:sync"
import "core:testing"
import mock "../../mock"

SETTINGS_PATHS :: [?]string{"openid_connect/providers/providers.local.txt", "providers/providers.local.txt", "providers.local.txt"}

// Where the text goes: nil prints it as it happens (the address has to be seen before the tool waits), a test gives a builder
capture: ^strings.Builder

// --revoke: after the login, revoke the refresh token at the provider and try to use it again (it must be refused): the live check of oidc.Revoke
// --verbose: what the provider answered at every poll of the device flow (the error word only, never a token)
verbose: bool

// Called every turn while a login waits (instead of a short sleep): a test plays the browser and steps the provider here. `login` is nil in the device flow.
Idle: proc(login: ^oidc.Login)

// The login that is running, for the idle hook of a test
current_login: ^oidc.Login

// --revoke, read by the step that shows the refresh
revoke_check: bool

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

failed :: proc(text: string, code: int) -> int {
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
    timeout: f64 = 300
    verbose = false
    device_flow: bool
    for i := 0; i < len(arguments); i += 1 {
        switch arguments[i] {
        case "--no-browser": open_browser = false
        case "--verbose": verbose = true
        case "--device": device_flow = true
        case "--revoke": revoke_check = true
        case "--file":
            i += 1
            if i < len(arguments) { settings_path = arguments[i] }
        case "--issuer":
            i += 1
            if i < len(arguments) { issuer = arguments[i] }
        case "--timeout":
            i += 1
            if i < len(arguments) {
                seconds: f64
                for c in arguments[i] {
                    if c < '0' || c > '9' { seconds = 0; break }
                    seconds = seconds * 10 + f64(c - '0')
                }
                if seconds > 0 { timeout = seconds }
            }
        case: name = arguments[i]
        }
    }
    preset: oidc.Preset
    switch name {
    case "discord": preset = .DISCORD
    case "google": preset = .GOOGLE
    case "github": preset = .GITHUB
    case "spacetimeauth": preset = .SPACETIMEAUTH
    case: return failed("usage: odin run openid_connect/tool/login -- discord|google|github|spacetimeauth [--no-browser] [--file path] [--timeout seconds] [--issuer url]", 2)
    }
    text, found := readSettings(settings_path)
    if !found { return failed("no settings file: copy openid_connect/providers/providers.example.txt to openid_connect/providers/providers.local.txt", 2) }
    config: oidc.ClientConfig = oidc.ClientConfigRead(text, name, oidc.PresetConfig(preset, ""))
    if issuer != "" { config.issuer = issuer }
    if config.client_id == "" || strings.has_prefix(config.client_id, "YOUR_") {
        return failed(fmt.tprintf("%s.client_id is not set in the settings file (see openid_connect/providers/README.md)", name), 2)
    }
    say(fmt.tprintf("%s: client id %s...", name, config.client_id[:min(6, len(config.client_id))]))
    if preset == .GITHUB {
        // the browser flow needs the secret of the OAuth App (GitHub asks for it at the token exchange); without one, or with --device, the device flow (a code to type)
        if device_flow || config.client_secret == "" {
            if !device_flow { say("no github.client_secret in the settings: the device flow (a code to type) is used; with the secret the browser flow has no code") }
            return githubDevice(config, issuer, timeout, open_browser)
        }
    }
    return browserLogin(config, open_browser, timeout)
}

readSettings :: proc(explicit: string) -> (text: string, found: bool) {
    paths: [3]string = SETTINGS_PATHS
    if explicit != "" {
        data, error := os.read_entire_file(explicit, context.temp_allocator)
        return string(data), error == nil
    }
    for path in paths {
        data, error := os.read_entire_file(path, context.temp_allocator)
        if error == nil { return string(data), true }
    }
    return "", false
}

waitTurn :: proc(login: ^oidc.Login) {
    if Idle != nil { Idle(login) } else { time.sleep(50 * time.Millisecond) }
}

browserLogin :: proc(config: oidc.ClientConfig, open_browser: bool, timeout: f64) -> int {
    login: ^oidc.Login = new(oidc.Login)
    defer free(login)
    current_login = login
    defer current_login = nil
    if !oidc.LoginBegin(login, config) { return failed(fmt.tprintf("login did not start: %s", oidc.LoginError(login)), 1) }
    say(fmt.tprintf("redirect address to register at the provider: %s", redirectOf(login)))
    // the address is always printed: a browser that starts cold takes seconds, or opens somewhere else
    say(fmt.tprintf("open this address in a browser:\n%s", oidc.LoginUrl(login)))
    if open_browser && oidc.LoginOpenBrowser(login) { say("the browser was asked to open it") }
    started: time.Tick = time.tick_now()
    reported: int
    for oidc.LoginPoll(login) == .WAITING {
        if time.duration_seconds(time.tick_since(started)) > timeout { return failed("no answer in time", 1) }
        // a callback that is not ours is ignored (an older tab): say what it carried, so that a stale tab is not a mystery
        if login.rejected_count != reported {
            reported = login.rejected_count
            say(fmt.tprintf("ignored a callback that is not of this login: it carried [%s], this login expects state %q", string(login.rejected[:login.rejected_length]), string(login.state_value[:login.state_length])))
        }
        waitTurn(login)
    }
    if login.state != .DONE { return failed(fmt.tprintf("login failed: %s", oidc.LoginError(login)), 1) }
    if config.oauth_only {
        say("login ok (an OAuth 2.0 login: an access token, not an ID token; the provider named the person)")
        user: string = oidc.LoginUserinfo(login)
        for field in ([]string{"login", "name", "html_url"}) {
            if value, has := oidc.JsonString(user, field); has { say(fmt.tprintf("  %-8s %s", field, value)) }
        }
        if id, has := oidc.JsonInt(user, "id"); has { say(fmt.tprintf("  id       %d", id)) }
        return 0
    }
    claims: oidc.JwtClaims = login.claims
    say("login ok, the ID token is verified (signature, issuer, audience, expiry, nonce)")
    say(fmt.tprintf("  issuer   %s", claims.issuer))
    say(fmt.tprintf("  subject  %s", claims.subject))
    say(fmt.tprintf("  audience is the client id: %v", oidc.JwtAudienceHas(claims, config.client_id)))
    switch login.tokens.client_auth {
    case .NONE: say("  client authentication: none (a public client, no secret in the settings)")
    case .BASIC: say("  client authentication: the secret in the Authorization header (HTTP Basic)")
    case .FORM: say("  client authentication: the secret in the form")
    case .WITHOUT_SECRET:
        say("  client authentication: the provider refused the secret and accepted the request WITHOUT it: this client is a public client (PKCE, no secret). Delete client_secret of this provider from the settings file.")
    }
    if name, has_name := oidc.LoginDisplayName(login); has_name { say(fmt.tprintf("  name     %s", name)) }
    for field in ([]string{"email", "email_verified", "picture"}) {
        if value, has := oidc.JsonString(claims.payload, field); has { say(fmt.tprintf("  %-8s %s", field, value)) }
    }
    say(fmt.tprintf("  refresh token: %v, ID token %d characters, expires in %d s", login.tokens.refresh_token != "", len(login.tokens.id_token), login.tokens.expires_in))
    if login.tokens.refresh_token != "" {
        refreshed: ^oidc.Tokens = new(oidc.Tokens)
        defer free(refreshed)
        say(fmt.tprintf("  refresh works: %v", oidc.Refresh(&login.metadata, config, login.tokens.refresh_token, refreshed)))
        if refreshed.error != "" { say(fmt.tprintf("  refresh answer: %s %s", refreshed.error, refreshed.error_description)) }
        if refreshed.error == "invalid_client" && config.client_secret == "" {
            say("  this provider wants the client secret to refresh a token (the login itself needs none): put it as `<provider>.client_secret = ...` in providers.local.txt (git ignored, never a committed file), or let the person log in again when the token ends")
        }
        if revoke_check {
            // a provider that rotates gives a new refresh token at the refresh: that is the one that is alive now
            alive: string = refreshed.refresh_token if refreshed.refresh_token != "" else login.tokens.refresh_token
            say(fmt.tprintf("  revocation endpoint: %s", login.metadata.revocation_endpoint if login.metadata.revocation_endpoint != "" else "(none in the discovery document)"))
            say(fmt.tprintf("  revoke answered success: %v", oidc.Revoke(&login.metadata, config, alive, "refresh_token")))
            again: ^oidc.Tokens = new(oidc.Tokens)
            defer free(again)
            still: bool = oidc.Refresh(&login.metadata, config, alive, again)
            say(fmt.tprintf("  refresh after the revocation works: %v (%s)", still, again.error))
        }
    }
    info: [16384]u8
    if user, ok := oidc.Userinfo(&login.metadata, login.tokens.access_token, info[:]); ok {
        subject, _ := oidc.JsonString(user, "sub")
        say(fmt.tprintf("  userinfo: %d bytes of JSON, subject %s", len(user), subject))
        say(fmt.tprintf("  userinfo fields: %s", fieldNames(user)))          // names only: a provider that keeps the name under another key shows up here
    }
    return 0
}

redirectOf :: proc(login: ^oidc.Login) -> string {
    url: string = oidc.LoginUrl(login)
    at: int = strings.index_byte(url, '?')
    if at < 0 { return "(see the address)" }
    buffer := make([]u8, 256, context.temp_allocator)
    query: string = oidc.QueryValue(url[at + 1:], "redirect_uri", buffer)
    return query if query != "" else "(see the address)"
}

githubDevice :: proc(config: oidc.ClientConfig, issuer: string, timeout: f64, open_browser: bool) -> int {
    metadata: ^oidc.Metadata = new(oidc.Metadata)
    defer free(metadata)
    oidc.PresetMetadataGithub(metadata)
    if issuer != "" {
        metadata.device_authorization_endpoint = fmt.tprintf("%s/device", issuer)
        metadata.token_endpoint = fmt.tprintf("%s/token", issuer)
        metadata.userinfo_endpoint = fmt.tprintf("%s/userinfo", issuer)
    }
    device: ^oidc.DeviceCode = new(oidc.DeviceCode)
    defer free(device)
    if !oidc.DeviceStart(metadata, config, device) {
        return failed("GitHub refused the device flow: is \"Enable Device Flow\" ticked for the OAuth App, and is the client id right?", 1)
    }
    say(fmt.tprintf("open %s and type the code  %s", device.verification_uri, device.user_code))
    // like the other providers: the browser is asked to open the page (the code is still typed there, GitHub gives no address that carries it)
    if open_browser {
        page: string = device.verification_uri_complete if device.verification_uri_complete != "" else device.verification_uri
        if oidc.BrowserOpen(page) { say("the browser was asked to open it") }
    }
    tokens: ^oidc.Tokens = new(oidc.Tokens)
    defer free(tokens)
    started: time.Tick = time.tick_now()
    limit: f64 = min(timeout, f64(device.expires_in)) if device.expires_in > 0 else timeout
    last_state: oidc.DevicePollState = .FAILED
    last_error: string
    for {
        state: oidc.DevicePollState = oidc.DevicePoll(metadata, config, device, tokens)
        if verbose && (state != last_state || tokens.error != last_error) {
            say(fmt.tprintf("  poll after %.0f s: %v %s", time.duration_seconds(time.tick_since(started)), state, tokens.error))
            last_state, last_error = state, strings.clone(tokens.error, context.temp_allocator)
        }
        if state == .DONE { break }
        if state != .PENDING { return failed(fmt.tprintf("device flow ended: %v (%s)", state, tokens.error), 1) }
        if time.duration_seconds(time.tick_since(started)) > limit {
            // the wait is `--timeout` (300 s by default), the code of GitHub lives longer: say which of the two ended it
            if device.expires_in > 0 && limit >= f64(device.expires_in) { return failed("the code expired", 1) }
            return failed(fmt.tprintf("no approval in %.0f seconds (the code is still valid for a while: --timeout seconds waits longer)", timeout), 1)
        }
        waitTurn(nil)
    }
    info: [16384]u8
    user, ok := oidc.Userinfo(metadata, tokens.access_token, info[:])
    if !ok { return failed("login ok but the user could not be read", 1) }
    say("login ok (GitHub gives an access token, not an ID token)")
    for field in ([]string{"login", "name", "html_url", "sub"}) {
        if value, has := oidc.JsonString(user, field); has { say(fmt.tprintf("  %-8s %s", field, value)) }
    }
    if id, has := oidc.JsonInt(user, "id"); has { say(fmt.tprintf("  id       %d", id)) }
    return 0
}

// The names of the top level fields of a JSON object, for the person who tries a provider (never the values)
fieldNames :: proc(json_text: string) -> string {
    value, error := json.parse(transmute([]u8)json_text, json.DEFAULT_SPECIFICATION, true, context.temp_allocator)
    if error != .None { return "(not JSON)" }
    object, is_object := value.(json.Object)
    if !is_object { return "(not an object)" }
    names: [dynamic]string
    names.allocator = context.temp_allocator
    for key in object { append(&names, key) }
    slice.sort(names[:])
    return strings.join(names[:], ", ", context.temp_allocator)
}

// ============================================================ tests

// The tool against the mock provider of openid_connect/mock: the whole of `run` (the settings file, the address it prints, the wait, the checks, what it prints about the person), with the browser played by an
// idle hook. The tests set globals of the tool and of the oidc library: they take a lock.

@(private = "file")
tests_lock: sync.Mutex

@(private = "file")
Player :: struct {
    provider: ^mock.Provider,
    play: bool,                 // does the "browser" open the address (false: nobody answers)
    played: bool,
}

@(private = "file")
player: Player

// The waits of the HTTP client of the oidc library step the provider, and the login of the tool (the browser's request to the loopback address is answered by it)
@(private = "file")
httpIdle :: proc(user: rawptr) {
    mock.Step(player.provider)
    if current_login != nil && current_login.state == .WAITING && !current_login.busy { oidc.LoginPoll(current_login) }
}

// What the browser does: open the login page and follow its redirect back to the program
@(private = "file")
browser :: proc(login: ^oidc.Login) {
    buffer := make([]u8, 4096)
    callback := make([]u8, 4096)
    defer { delete(buffer); delete(callback) }
    first, ok := oidc.Request(oidc.LoginUrl(login), "GET", nil, nil, buffer)
    if !ok || first.location == "" { return }
    location: string = strings.clone(first.location, context.temp_allocator)
    _, _ = oidc.Request(location, "GET", nil, nil, callback)
}

@(private = "file")
idle :: proc(login: ^oidc.Login) {
    mock.Step(player.provider)
    if login != nil && player.play && !player.played && oidc.LoginUrl(login) != "" {
        player.played = true
        browser(login)
    }
}

// Starts a provider and the hooks, runs the tool with a settings file that names `provider_name`, returns the exit code and what the tool said
@(private = "file")
runTool :: proc(options: mock.Options, fault: mock.Fault, provider_name: string, extra: []string, play: bool, output: ^strings.Builder, more_settings: string = "", browser: bool = false) -> int {
    provider := new(mock.Provider)
    defer free(provider)
    if !mock.Start(provider, options) { return -1 }
    defer mock.Stop(provider)
    provider.fault = fault
    player = {provider = provider, play = play}
    oidc.HttpIdle, oidc.HttpIdleUser = httpIdle, nil
    Idle = idle
    capture = output
    defer {
        oidc.HttpIdle, oidc.HttpIdleUser = nil, nil
        Idle, capture = nil, nil
    }
    file: string = fmt.tprintf("login_tool_test_%s.txt", provider_name)
    _ = os.write_entire_file(file, fmt.tprintf("%s.client_id = %s\n%s", provider_name, options.client_id, more_settings))
    defer _ = os.remove(file)
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, provider_name)
    if !browser { append(&arguments, "--no-browser") }
    append(&arguments, "--file", file, "--issuer", mock.Issuer(provider), "--timeout", "20")
    append(&arguments, ..extra)
    return run(arguments[:])
}

@(test)
test_a_browser_login_prints_the_verified_claims :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .ES256, client_id = "game", subject = "user-1", email = "a@b.c"}, .NONE, "google", nil, true, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 0)
    for part in ([]string{"google: client id game...", "redirect address to register at the provider: http://127.0.0.1:", "/callback", "open this address in a browser:", "login ok", "subject  user-1",
        "audience is the client id: true", "email    a@b.c", "refresh works: true", "userinfo:"}) {
        testing.expectf(t, strings.contains(text, part), "the output has %q: %s", part, text)
    }
    // nothing secret is printed: no JWT (they start with eyJ), no access or refresh token
    testing.expect(t, !strings.contains(text, "eyJ"), "no ID token in the output")
    testing.expect(t, !strings.contains(text, "access-"), "no access token in the output")
}

@(test)
test_a_token_for_another_application_ends_the_login :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .RS256, client_id = "game", subject = "user-1"}, .WRONG_AUDIENCE, "discord", nil, true, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 1)
    testing.expectf(t, strings.contains(text, "login failed"), "it says so: %s", text)
    testing.expect(t, !strings.contains(text, "login ok"), "no success is claimed")
}

@(test)
test_a_provider_that_wants_the_secret_for_a_refresh :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .RS256, client_id = "game", subject = "user-1", refresh_secret = "s3cret"}, .NONE, "discord", nil, true, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, strings.contains(text, "refresh works: false") && strings.contains(text, "refresh answer: invalid_client"), "the refusal is shown: %s", text)
    testing.expectf(t, strings.contains(text, "client_secret") && strings.contains(text, "git ignored"), "and what to do about it: %s", text)

    // with the secret in the settings file the refresh works, and the hint is not shown
    strings.builder_reset(&output)
    code = runTool({algorithm = .RS256, client_id = "game", subject = "user-1", refresh_secret = "s3cret"}, .NONE, "discord", nil, true, &output, "discord.client_secret = s3cret\n")
    text = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, strings.contains(text, "refresh works: true") && !strings.contains(text, "refresh answer"), "the secret of the file is used: %s", text)
    testing.expect(t, !strings.contains(text, "s3cret"), "the secret is never printed")
}

// SpacetimeAuth: a client registered as public refuses a secret; the login works without it and the tool tells the person that the secret in the settings is not needed
@(test)
test_a_secret_for_a_public_client_is_reported :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .ES256, client_id = "game", subject = "user-1", client_auth = .PUBLIC}, .NONE, "spacetimeauth", nil, true, &output, "spacetimeauth.client_secret = not-needed\n")
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, strings.contains(text, "login ok") && strings.contains(text, "WITHOUT it") && strings.contains(text, "Delete client_secret"), "the login works and the person is told: %s", text)
    testing.expect(t, !strings.contains(text, "not-needed"), "the secret is never printed")

    // a client that takes the secret: Basic, said so
    strings.builder_reset(&output)
    code = runTool({algorithm = .ES256, client_id = "game", subject = "user-1", client_secret = "s3", client_auth = .BASIC_ONLY}, .NONE, "spacetimeauth", nil, true, &output, "spacetimeauth.client_secret = s3\n")
    text = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, strings.contains(text, "HTTP Basic") && !strings.contains(text, "WITHOUT it"), "Basic: %s", text)

    // no secret in the settings: said so
    strings.builder_reset(&output)
    code = runTool({algorithm = .ES256, client_id = "game", subject = "user-1"}, .NONE, "spacetimeauth", nil, true, &output)
    text = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, strings.contains(text, "none (a public client"), "no secret: %s", text)
}

@(test)
test_the_name_comes_from_the_user_info_when_the_token_has_none :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .RS256, client_id = "game", subject = "user-1", userinfo_name = "Ada Lovelace"}, .NONE, "discord", nil, true, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, strings.contains(text, "name     Ada Lovelace"), "the name of the user info is shown: %s", text)
}

@(test)
test_a_login_nobody_answers_times_out :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .ES256, client_id = "game", subject = "user-1"}, .NONE, "google", {"--timeout", "1"}, false, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 1)
    testing.expectf(t, strings.contains(text, "no answer in time") && strings.contains(text, "open this address"), "the address was shown and the wait ended: %s", text)
}

@(test)
test_the_github_device_flow :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    code: int = runTool({algorithm = .ES256, client_id = "game", subject = "user-9"}, .NONE, "github", nil, false, &output)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 0)
    for part in ([]string{"WDJB-MJHT", "login ok (GitHub gives an access token, not an ID token)", "sub      user-9"}) {
        testing.expectf(t, strings.contains(text, part), "the output has %q: %s", part, text)
    }
    testing.expect(t, !strings.contains(text, "access-"), "no access token in the output")
}

@(test)
test_github_in_the_browser_has_no_code_and_names_the_person_from_the_user_info :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    // with a secret in the settings the browser flow runs: the address of the login, the callback, an access token and no ID token check
    code: int = runTool({algorithm = .ES256, client_id = "game", client_secret = "s3cret", subject = "user-9", userinfo_name = "Ada Lovelace"}, .NONE, "github", nil, true, &output, "github.client_secret = s3cret\n")
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, strings.contains(text, "open this address") && !strings.contains(text, "type the code"), "the browser flow, no code: %s", text)
    testing.expectf(t, strings.contains(text, "OAuth 2.0 login") && strings.contains(text, "name     Ada Lovelace"), "the person comes from the user info: %s", text)
    testing.expect(t, !strings.contains(text, "eyJ") && !strings.contains(text, "access-") && !strings.contains(text, "s3cret"), "no token or secret in the output")
    // --device keeps the device flow, and so does a settings file without a secret
    strings.builder_reset(&output)
    code = runTool({algorithm = .ES256, client_id = "game", subject = "user-9"}, .NONE, "github", {"--device"}, false, &output)
    testing.expect(t, code == 0 && strings.contains(strings.to_string(output), "type the code"), "--device")
    strings.builder_reset(&output)
    code = runTool({algorithm = .ES256, client_id = "game", subject = "user-9"}, .NONE, "github", nil, false, &output)
    testing.expect(t, code == 0 && strings.contains(strings.to_string(output), "no github.client_secret"), "no secret: the device flow, and it says why")
}

@(test)
test_the_github_device_flow_opens_the_browser_at_the_code_page :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    opened = false
    oidc.BrowserLauncher = proc(command: []string) -> bool {
        for part in command {
            if strings.contains(part, "/activate") { opened = true }
        }
        return true
    }
    defer oidc.BrowserLauncher = nil
    code: int = runTool({algorithm = .ES256, client_id = "game", subject = "user-9"}, .NONE, "github", nil, false, &output, "", true)
    text: string = strings.to_string(output)
    testing.expect_value(t, code, 0)
    testing.expectf(t, opened && strings.contains(text, "the browser was asked to open it"), "the page of the code was opened: %s", text)
}

@(private = "file")
opened: bool

@(test)
test_the_device_code_of_an_unknown_client_is_refused :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    capture = &output
    defer capture = nil
    _ = os.write_entire_file("login_tool_test_refused.txt", "github.client_id = some-id\n")
    defer _ = os.remove("login_tool_test_refused.txt")
    // nothing listens at this address: the device flow cannot start
    code: int = run({"github", "--file", "login_tool_test_refused.txt", "--issuer", "http://127.0.0.1:9", "--timeout", "2"})
    testing.expect_value(t, code, 1)
    testing.expect(t, strings.contains(strings.to_string(output), "refused the device flow"))
}

@(test)
test_usage_and_settings_errors_end_with_code_2 :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    output: strings.Builder
    defer strings.builder_destroy(&output)
    capture = &output
    defer capture = nil
    _ = os.write_entire_file("login_tool_test_placeholder.txt", "discord.client_id = YOUR_DISCORD_APPLICATION_ID\n")
    _ = os.write_entire_file("login_tool_test_empty.txt", "# nothing\n")
    defer {
        _ = os.remove("login_tool_test_placeholder.txt")
        _ = os.remove("login_tool_test_empty.txt")
    }

    testing.expect_value(t, run({}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "usage"), "no provider: the usage")
    strings.builder_reset(&output)
    testing.expect_value(t, run({"facebook"}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "usage"), "an unknown provider: the usage")
    strings.builder_reset(&output)
    testing.expect_value(t, run({"discord", "--file", "login_tool_test_does_not_exist.txt"}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "no settings file"), "a missing file")
    strings.builder_reset(&output)
    testing.expect_value(t, run({"discord", "--file", "login_tool_test_placeholder.txt"}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "discord.client_id is not set"), "the placeholder of the example file is not an id")
    strings.builder_reset(&output)
    testing.expect_value(t, run({"google", "--file", "login_tool_test_empty.txt"}), 2)
    testing.expect(t, strings.contains(strings.to_string(output), "google.client_id is not set"), "a provider that is not in the file")
}

@(test)
test_the_settings_reader_reports_a_missing_file :: proc(t: ^testing.T) {
    _, found := readSettings("login_tool_test_nothing_here.txt")
    testing.expect(t, !found)
}

@(test)
test_the_field_names_of_json_are_listed_without_values :: proc(t: ^testing.T) {
    testing.expect_value(t, fieldNames(`{"sub":"secret-1","email":"a@b.c","picture":"https://x/y.png"}`), "email, picture, sub")
    testing.expect_value(t, fieldNames(`{}`), "")
    testing.expect_value(t, fieldNames(`[1,2]`), "(not an object)")
    testing.expect_value(t, fieldNames(`not json`), "(not JSON)")
    testing.expect(t, !strings.contains(fieldNames(`{"sub":"secret-1"}`), "secret-1"), "never a value")
}
