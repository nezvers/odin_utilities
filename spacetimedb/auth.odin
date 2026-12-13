package spacetimedb

// Signing in with an OpenID Connect provider (SpacetimeAuth, Auth0, Keycloak, Google through them, a provider of your own): the library `odin_utilities/oidc` does the login (a browser, PKCE, the
// keys of the provider checked); this file hands its ID token to the connection. SpacetimeDB takes the ID token as the token of the client, fetches the provider's keys itself, and makes the identity
// from the issuer and the subject: the same person is the same identity on every device and every database that trusts the provider.
//
//     login: ^oidc.Login = new(oidc.Login)
//     oidc.LoginBegin(login, AuthSpacetimeAuth("my-client-id")); oidc.LoginOpenBrowser(login)
//     for oidc.LoginPoll(login) == .WAITING { ... a frame ... }
//     session: AuthSession = AuthSessionFrom(login)
//     ConnectionOpen(&connection, {endpoint = ..., database = ..., token = AuthToken(&session), refresh = AuthRefresh, refresh_user = &session}, ...)
//
// `refresh` makes a reconnect use a fresh token: the ID token is short lived, the refresh token (when the provider gave one) gets a new one without the person. A module decides which providers
// it trusts: module.RequireClaims (spacetimedb/module/jwt.odin).

import oidc "../openid_connect"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import mock "../openid_connect/mock"

AUTH_SPACETIMEAUTH :: "https://auth.spacetimedb.com/oidc"

// The configuration of a client of SpacetimeAuth (a project of its own on spacetimedb.com: its client id; the redirect `http://127.0.0.1:<port>/callback` has to be one of the redirect URIs of
// that client, so give `redirect_port` a fixed port and register it)
AuthSpacetimeAuth :: proc(client_id: string, redirect_port: int = 0) -> oidc.ClientConfig {
    return {issuer = AUTH_SPACETIMEAUTH, client_id = client_id, redirect_port = redirect_port}
}

// What a connection needs of a login, kept between the first connection and the next ones
AuthSession :: struct {
    metadata: oidc.Metadata,
    config: oidc.ClientConfig,
    tokens: oidc.Tokens,
    claims_scratch: [4096]u8,
    expires: i64,               // when the ID token stops being good (seconds since the Unix epoch)
    service: bool,              // a program, not a person (`AuthSessionService`): the token is the access token of the client credentials grant, renewed by asking again
    service_scope: [128]u8,
    service_scope_length: int,
    error: string,
}

// A session from a login that is DONE (the tokens and the provider's document are copied)
AuthSessionFrom :: proc(session: ^AuthSession, login: ^oidc.Login) -> bool {
    if login.state != .DONE { return false }
    session.metadata, session.config, session.tokens = login.metadata, login.config, login.tokens
    // a copy of a struct that keeps its strings in its own storage still points into the original: the strings are made again over the copy
    rebaseMetadata(&session.metadata, uintptr(raw_data(login.metadata.storage[:])))
    rebaseTokens(&session.tokens, uintptr(raw_data(login.tokens.storage[:])))
    claims, ok := oidc.JwtClaimsRead(session.tokens.id_token, session.claims_scratch[:])
    session.expires = claims.expires
    return ok
}

// A session from a refresh token that was kept from an earlier sign in (`oidc.StoreRead`): the provider is discovered, the token is renewed, and the new ID token is verified like one of a login (signature,
// issuer, audience, expiry; there is no nonce, nobody was redirected). The refresh token may be replaced by the provider: keep `session.tokens.refresh_token` (`oidc.StoreWrite`). False, and
// `session.error`, when the provider cannot be reached, refuses the token (revoked, expired: the person has to sign in again) or sends no ID token (ask `offline_access` and `openid`).
AUTH_UNREACHABLE :: "the provider cannot be reached"          // the only error that is no answer of the provider: the stored sign in may still be good

AuthSessionFromRefresh :: proc(session: ^AuthSession, config: oidc.ClientConfig, refresh_token: string) -> bool {
    session^ = {}
    session.config = config
    if !oidc.Discover(config.issuer, &session.metadata) {
        session.error = AUTH_UNREACHABLE
        return false
    }
    if !oidc.Refresh(&session.metadata, config, refresh_token, &session.tokens) {
        session.error = "the provider refused the stored sign in"
        return false
    }
    if session.tokens.id_token == "" {
        session.error = "the provider sent no ID token"
        return false
    }
    keys: ^oidc.KeySet = new(oidc.KeySet)
    defer free(keys)
    if !oidc.FetchKeys(&session.metadata, keys) {
        session.error = "the keys of the provider could not be fetched"
        return false
    }
    claims, error := oidc.JwtVerify(session.tokens.id_token, keys, {issuer = session.metadata.issuer, audience = config.client_id}, session.claims_scratch[:])
    if error != .NONE {
        session.error = oidc.VerifyErrorText(error)
        return false
    }
    session.expires = claims.expires
    return true
}

@(private)
rebased :: proc(storage: []u8, old_start: uintptr, text: string) -> string {
    if len(text) == 0 { return "" }
    start: int = int(uintptr(raw_data(text)) - old_start)
    return string(storage[start:start + len(text)])
}

@(private)
rebaseMetadata :: proc(metadata: ^oidc.Metadata, old_start: uintptr) {
    metadata.issuer = rebased(metadata.storage[:], old_start, metadata.issuer)
    metadata.authorization_endpoint = rebased(metadata.storage[:], old_start, metadata.authorization_endpoint)
    metadata.token_endpoint = rebased(metadata.storage[:], old_start, metadata.token_endpoint)
    metadata.jwks_uri = rebased(metadata.storage[:], old_start, metadata.jwks_uri)
    metadata.userinfo_endpoint = rebased(metadata.storage[:], old_start, metadata.userinfo_endpoint)
    metadata.device_authorization_endpoint = rebased(metadata.storage[:], old_start, metadata.device_authorization_endpoint)
    metadata.end_session_endpoint = rebased(metadata.storage[:], old_start, metadata.end_session_endpoint)
    metadata.revocation_endpoint = rebased(metadata.storage[:], old_start, metadata.revocation_endpoint)
}

@(private)
rebaseTokens :: proc(tokens: ^oidc.Tokens, old_start: uintptr) {
    tokens.id_token = rebased(tokens.storage[:], old_start, tokens.id_token)
    tokens.access_token = rebased(tokens.storage[:], old_start, tokens.access_token)
    tokens.refresh_token = rebased(tokens.storage[:], old_start, tokens.refresh_token)
    tokens.token_type = rebased(tokens.storage[:], old_start, tokens.token_type)
    tokens.error, tokens.error_description = "", ""
}

// The token for the connection: the ID token (a service has the access token of its grant)
AuthToken :: proc(session: ^AuthSession) -> string {
    return session.tokens.access_token if session.service else session.tokens.id_token
}

// A session for a program that is not a person (a dedicated server that talks to the database as itself): the client credentials grant with the client id and secret of `config`, `scope` is what the
// provider takes as the audience (the one the module trusts). The token is checked like any other (signature, issuer, audience, expiry) and has to carry a subject: SpacetimeDB makes the identity of
// issuer + subject, so a provider whose service tokens have none (Auth0 gives `<client>@clients`, others do not) cannot be used. `AuthRefresh` asks again before it ends: there is no refresh token.
AuthSessionService :: proc(session: ^AuthSession, config: oidc.ClientConfig, scope: string) -> bool {
    session^ = {}
    session.config, session.service = config, true
    session.service_scope_length = copy(session.service_scope[:], scope)
    if !oidc.Discover(config.issuer, &session.metadata) {
        session.error = AUTH_UNREACHABLE
        return false
    }
    return authServiceRenew(session)
}

@(private)
authServiceRenew :: proc(session: ^AuthSession) -> bool {
    renewed: ^oidc.Tokens = new(oidc.Tokens)
    defer free(renewed)
    scope: string = string(session.service_scope[:session.service_scope_length])
    if !oidc.ClientCredentials(&session.metadata, session.config, scope, renewed) || renewed.access_token == "" {
        session.error = "the provider refused the service login"
        return false
    }
    keys: ^oidc.KeySet = new(oidc.KeySet)
    defer free(keys)
    if !oidc.FetchKeys(&session.metadata, keys) {
        session.error = "the keys of the provider could not be fetched"
        return false
    }
    scratch: [4096]u8
    claims, error := oidc.JwtVerify(renewed.access_token, keys, {issuer = session.metadata.issuer, audience = scope}, scratch[:])
    if error != .NONE {
        session.error = "the service token has no subject" if error == .MALFORMED else oidc.VerifyErrorText(error)
        return false
    }
    session.tokens = renewed^
    rebaseTokens(&session.tokens, uintptr(raw_data(renewed.storage[:])))
    session.expires = claims.expires
    return true
}

// For `ConnectionConfig.refresh`: the ID token, renewed with the refresh token when it is about to expire (or has). A provider that cannot be reached leaves the old one in use: the server says
// when it is no longer good.
AuthRefresh :: proc(user: rawptr) -> string {
    session: ^AuthSession = cast(^AuthSession)user
    if session.service {
        if oidc.NowUnix() + 60 >= session.expires { _ = authServiceRenew(session) }       // a failure keeps the old token: the server says when it is no longer good
        return session.tokens.access_token
    }
    if session.tokens.refresh_token != "" && oidc.NowUnix() + 60 >= session.expires {
        renewed: ^oidc.Tokens = new(oidc.Tokens)
        defer free(renewed)
        if oidc.Refresh(&session.metadata, session.config, session.tokens.refresh_token, renewed) && renewed.id_token != "" {
            session.tokens = renewed^
            rebaseTokens(&session.tokens, uintptr(raw_data(renewed.storage[:])))
            claims, ok := oidc.JwtClaimsRead(session.tokens.id_token, session.claims_scratch[:])
            if ok { session.expires = claims.expires }
        } else {
            session.error = "the login could not be renewed"
        }
    }
    return session.tokens.id_token
}

// The identity the server gives to a login of `issuer` and `subject`, computed here (no connection needed): the wire order of `Identity`, the reverse of the hex text
IdentityFromClaims :: proc(issuer: string, subject: string) -> Identity {
    hex_order: [32]u8 = oidc.IdentityBytesFromClaims(issuer, subject)
    identity: Identity
    for i in 0 ..< 32 { identity[i] = hex_order[31 - i] }
    return identity
}

// ============================================================ tests

// A game that signs its players in with OpenID Connect, end to end on one computer: a provider of our own (openid_connect/mock), the login of the oidc library (a browser that is played by the test), a
// SpacetimeDB server that is asked to trust a token of that provider (it fetches the discovery document and the keys from the provider while the client connects), and a module (module/example/auth)
// that lets in only the issuer and audience that it was told. Skipped without the server and the module (`odin run spacetimedb/tool/setup`).

@(private = "file")
AuthPair :: struct {
    provider: ^mock.Provider,
    login: ^oidc.Login,
}

@(private = "file")
authIdle :: proc(user: rawptr) {
    pair: ^AuthPair = cast(^AuthPair)user
    mock.Step(pair.provider)
    if pair.login != nil && pair.login.state == .WAITING && !pair.login.busy { oidc.LoginPoll(pair.login) }
}

@(test)
test_a_module_lets_in_the_players_of_the_provider_it_trusts :: proc(t: ^testing.T) {
    module_path: string = FixturePath("auth-odin")
    if module_path == "" || !os.exists(ServerCliPath()) {
        fmt.println("[spacetimedb] no server or no auth module: run `odin run spacetimedb/tool/setup`")
        return
    }
    module, read_error := os.read_entire_file(module_path, context.temp_allocator)
    testing.expect(t, read_error == nil)
    root: string = "spacetimedb_test_server_auth_login"
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = 3190, in_memory = true}), "the server starts")
    defer ServerStop(&server)

    first_login: ^oidc.Login = new(oidc.Login)
    pair: AuthPair = {provider = new(mock.Provider), login = first_login}
    defer free(pair.provider)
    defer free(first_login)
    testing.expect(t, mock.Start(pair.provider, {algorithm = .ES256, client_id = "game", subject = "user-1", email = "a@b.c"}), "the provider starts")
    defer mock.Stop(pair.provider)
    // the waits of the client, of the login and of the server's own requests to the provider all step the provider
    oidc.HttpIdle, oidc.HttpIdleUser = authIdle, &pair
    StreamIdle, StreamIdleUser = authIdle, &pair
    defer {
        oidc.HttpIdle, oidc.HttpIdleUser = nil, nil
        StreamIdle, StreamIdleUser = nil, nil
    }
    issuer: string = mock.Issuer(pair.provider)

    // the owner publishes the module
    response := make([]u8, 8192)
    defer delete(response)
    _, token_view, made := IdentityCreate(server.endpoint, response)
    testing.expect(t, made)
    owner_token: string = strings.clone(string(token_view), context.temp_allocator)
    published: HttpResult = DatabasePublish(server.endpoint, "auth", module, owner_token, response)
    testing.expectf(t, published.ok && published.status == 200, "the module is published: %d %s", published.status, string(published.body))

    // a player signs in at the provider (the browser is played here)
    login: ^oidc.Login = pair.login
    testing.expect(t, oidc.LoginBegin(login, {issuer = issuer, client_id = "game"}), oidc.LoginError(login))
    buffer := make([]u8, 4096)
    callback := make([]u8, 4096)
    defer { delete(buffer); delete(callback) }
    first, ok := oidc.Request(oidc.LoginUrl(login), "GET", nil, nil, buffer)
    testing.expect(t, ok && first.status == 302)
    location: string = strings.clone(first.location, context.temp_allocator)
    _, _ = oidc.Request(location, "GET", nil, nil, callback)
    testing.expectf(t, login.state == .DONE, "the login: %s", oidc.LoginError(login))
    session: ^AuthSession = new(AuthSession)
    defer free(session)
    testing.expect(t, AuthSessionFrom(session, login))
    testing.expect(t, AuthToken(session) != "" && session.expires > 0)

    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)

    // the connections and their buffers are big: on the heap
    owner := new(Connection)
    anonymous := new(Connection)
    player := new(Connection)
    stranger := new(Connection)
    defer { free(owner); free(anonymous); free(player); free(stranger) }
    receive := make([]u8, 1 << 16)
    message := make([]u8, 1 << 16)
    defer { delete(receive); delete(message) }

    // the owner connects (no policy yet: anybody may) and says who is trusted
    testing.expect(t, ConnectionOpen(owner, {endpoint = server.endpoint, database = "auth", token = owner_token}, receive, message), owner.error)
    defer ConnectionClose(owner)
    _, greeted := ConnectionWait(owner, isInitial, nil, allocator)
    testing.expect(t, greeted)
    arguments: [256]u8
    writer: Writer = WriterMake(arguments[:])
    WriteString(&writer, issuer)
    WriteString(&writer, "game")
    request: u32 = ConnectionCallReducer(owner, "set_policy", WriterBytes(&writer))
    result, result_got := ConnectionWait(owner, proc(message: ServerMessage, user: rawptr) -> bool {
        _, is_result := message.(ReducerResult)
        return is_result
    }, nil, allocator)
    reducer_result, is_result := result.(ReducerResult)
    testing.expect(t, result_got && is_result && reducer_result.request_id == request && reducer_result.outcome == .OK, "the policy is set")

    // an anonymous player (a token of the server itself) is turned away now
    opened: bool = ConnectionOpen(anonymous, {endpoint = server.endpoint, database = "auth"}, receive, message)
    refused: bool = !opened
    if opened {
        _, got := ConnectionWait(anonymous, isInitial, nil, allocator)
        refused = !got
        ConnectionClose(anonymous)
    }
    testing.expect(t, refused, "an anonymous player is refused: the issuer is not the trusted one")

    // the player of the provider gets in, with the claims of the token
    player_receive := make([]u8, 1 << 16)
    player_message := make([]u8, 1 << 16)
    defer { delete(player_receive); delete(player_message) }
    testing.expect(t, ConnectionOpen(player, {endpoint = server.endpoint, database = "auth", token = AuthToken(session), refresh = AuthRefresh, refresh_user = session}, player_receive, player_message), player.error)
    defer ConnectionClose(player)
    player_initial, player_greeted := ConnectionWait(player, isInitial, nil, allocator)
    testing.expect(t, player_greeted, "the player of the trusted provider is let in")
    // the identity that the real server gave is the one computed from issuer and subject, without a connection
    greeting, is_greeting := player_initial.(InitialConnection)
    testing.expect(t, is_greeting && greeting.identity == IdentityFromClaims(issuer, "user-1"), "the server's identity is blake3(issuer|subject) with the checksum")
    sql: HttpResult = DatabaseSql(server.endpoint, "auth", "SELECT * FROM login", AuthToken(session), response)
    text: string = string(sql.body)
    testing.expectf(t, strings.contains(text, "user-1") && strings.contains(text, issuer) && strings.contains(text, "a@b.c") && strings.contains(text, "game"), "the module recorded the claims: %s", text)

    // a token of the same provider for another application is refused by the audience
    pair.provider.options.client_id = "other-game"
    other_login: ^oidc.Login = new(oidc.Login)
    defer free(other_login)
    pair.login = other_login
    testing.expect(t, oidc.LoginBegin(other_login, {issuer = issuer, client_id = "other-game"}), oidc.LoginError(other_login))
    other_first, other_ok := oidc.Request(oidc.LoginUrl(other_login), "GET", nil, nil, buffer)
    testing.expect(t, other_ok && other_first.status == 302)
    other_location: string = strings.clone(other_first.location, context.temp_allocator)
    _, _ = oidc.Request(other_location, "GET", nil, nil, callback)
    other_session: ^AuthSession = new(AuthSession)
    defer free(other_session)
    testing.expect(t, other_login.state == .DONE && AuthSessionFrom(other_session, other_login))
    stranger_opened: bool = ConnectionOpen(stranger, {endpoint = server.endpoint, database = "auth", token = AuthToken(other_session)}, receive, message)
    stranger_refused: bool = !stranger_opened
    if stranger_opened {
        _, got := ConnectionWait(stranger, isInitial, nil, allocator)
        stranger_refused = !got
        ConnectionClose(stranger)
    }
    testing.expect(t, stranger_refused, "a token for another application is refused")
}

@(test)
test_the_spacetimeauth_settings :: proc(t: ^testing.T) {
    config: oidc.ClientConfig = AuthSpacetimeAuth("client-1", 48217)
    testing.expect_value(t, config.issuer, "https://auth.spacetimedb.com/oidc")
    testing.expect_value(t, config.client_id, "client-1")
    testing.expect_value(t, config.redirect_port, 48217)
    testing.expect_value(t, config.client_secret, "")          // a game on a player's computer has no secret
    testing.expect_value(t, AuthSpacetimeAuth("x").redirect_port, 0)
}

// A person who signed in before: the stored refresh token gives a verified session without a browser. The provider rotates (a token works once), says no when the session was ended, and the ID token it
// sends is checked like one of a login (audience, expiry).
@(test)
test_a_session_is_restored_from_a_stored_refresh_token :: proc(t: ^testing.T) {
    // `pair.login` is pointed at a second login later in the test: the first one is freed through its own name (freeing `pair.login` at the end freed the second twice and leaked the first)
    first_login: ^oidc.Login = new(oidc.Login)
    pair: AuthPair = {provider = new(mock.Provider), login = first_login}
    defer { free(pair.provider); free(first_login) }
    testing.expect(t, mock.Start(pair.provider, {algorithm = .RS256, client_id = "game", subject = "user-restore", rotate_refresh = true}), "the provider starts")
    defer mock.Stop(pair.provider)
    oidc.HttpIdle, oidc.HttpIdleUser = authIdle, &pair
    defer { oidc.HttpIdle, oidc.HttpIdleUser = nil, nil }
    issuer: string = mock.Issuer(pair.provider)
    config: oidc.ClientConfig = {issuer = issuer, client_id = "game"}

    // the first sign in, with the browser (played here)
    testing.expect(t, oidc.LoginBegin(pair.login, config), oidc.LoginError(pair.login))
    buffer := make([]u8, 4096)
    callback := make([]u8, 4096)
    defer { delete(buffer); delete(callback) }
    first, ok := oidc.Request(oidc.LoginUrl(pair.login), "GET", nil, nil, buffer)
    testing.expect(t, ok && first.status == 302)
    location: string = strings.clone(first.location, context.temp_allocator)
    _, _ = oidc.Request(location, "GET", nil, nil, callback)
    testing.expectf(t, pair.login.state == .DONE, "the login: %s", oidc.LoginError(pair.login))
    stored: string = strings.clone(pair.login.tokens.refresh_token, context.temp_allocator)
    testing.expect(t, stored != "")

    // the next run: no browser
    restored: ^AuthSession = new(AuthSession)
    defer free(restored)
    testing.expectf(t, AuthSessionFromRefresh(restored, config, stored), "restored: %s", restored.error)
    testing.expect(t, AuthToken(restored) != "" && restored.expires > oidc.NowUnix())
    scratch: [2048]u8
    claims, claims_ok := oidc.JwtClaimsRead(AuthToken(restored), scratch[:])
    testing.expect(t, claims_ok)
    testing.expect_value(t, claims.subject, "user-restore")
    testing.expect(t, restored.tokens.refresh_token != "" && restored.tokens.refresh_token != stored, "the provider rotated the refresh token: the new one is the one to keep")

    // the old token is used up (a stolen copy of an old file is worth nothing), the new one works
    again: ^AuthSession = new(AuthSession)
    defer free(again)
    testing.expect(t, !AuthSessionFromRefresh(again, config, stored), "an old refresh token is refused")
    testing.expect(t, strings.contains(again.error, "refused"), again.error)
    newest: string = strings.clone(restored.tokens.refresh_token, context.temp_allocator)
    third: ^AuthSession = new(AuthSession)
    defer free(third)
    testing.expectf(t, AuthSessionFromRefresh(third, config, newest), "the new refresh token works: %s", third.error)

    // a token for another application is not accepted (the audience is the client id)
    other: ^AuthSession = new(AuthSession)
    defer free(other)
    testing.expect(t, !AuthSessionFromRefresh(other, {issuer = issuer, client_id = "another-game"}, strings.clone(third.tokens.refresh_token, context.temp_allocator)))
    testing.expect(t, strings.contains(other.error, "another application"), other.error)

    // a session that was ended at the provider
    fourth: ^AuthSession = new(AuthSession)
    defer free(fourth)
    live: string = strings.clone(third.tokens.refresh_token, context.temp_allocator)
    mock.RevokeRefreshTokens(pair.provider)
    testing.expect(t, !AuthSessionFromRefresh(fourth, config, live), "a revoked session is refused")

    // an ID token that has expired is not a session
    pair.provider.fault = .EXPIRED
    stale: ^AuthSession = new(AuthSession)
    defer free(stale)
    login2: ^oidc.Login = new(oidc.Login)
    defer free(login2)
    pair.provider.fault = .NONE
    pair.login = login2
    testing.expect(t, oidc.LoginBegin(login2, config), oidc.LoginError(login2))
    first2, ok2 := oidc.Request(oidc.LoginUrl(login2), "GET", nil, nil, buffer)
    testing.expect(t, ok2 && first2.status == 302)
    _, _ = oidc.Request(strings.clone(first2.location, context.temp_allocator), "GET", nil, nil, callback)
    fresh: string = strings.clone(login2.tokens.refresh_token, context.temp_allocator)
    pair.provider.fault = .EXPIRED
    testing.expect(t, !AuthSessionFromRefresh(stale, config, fresh), "an expired ID token is refused")
    testing.expect(t, strings.contains(stale.error, "expired"), stale.error)

    // a provider that cannot be reached
    nowhere: ^AuthSession = new(AuthSession)
    defer free(nowhere)
    testing.expect(t, !AuthSessionFromRefresh(nowhere, {issuer = "http://127.0.0.1:9", client_id = "game"}, "token"))
    testing.expect(t, strings.contains(nowhere.error, "cannot be reached"), nowhere.error)
}

// A program that is not a person (client credentials): its token is checked like any other, needs a subject, is renewed by asking again, and the server lets it in as one identity when the module trusts
// the issuer and the audience (the scope).
@(test)
test_a_service_connects_as_itself_with_the_client_credentials_grant :: proc(t: ^testing.T) {
    module_path: string = FixturePath("auth-odin")
    if module_path == "" || !os.exists(ServerCliPath()) {
        fmt.println("[spacetimedb] no server or no auth module: run `odin run spacetimedb/tool/setup`")
        return
    }
    module, read_error := os.read_entire_file(module_path, context.temp_allocator)
    testing.expect(t, read_error == nil)
    root: string = "spacetimedb_test_server_auth_service"
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = 3192, in_memory = true}), "the server starts")
    defer ServerStop(&server)

    pair: AuthPair = {provider = new(mock.Provider)}
    defer free(pair.provider)
    testing.expect(t, mock.Start(pair.provider, {algorithm = .ES256, client_id = "server", subject = "unused", service_secret = "s3cret", service_subject = "server@clients", lifetime = 30}), "the provider starts")
    defer mock.Stop(pair.provider)
    oidc.HttpIdle, oidc.HttpIdleUser = authIdle, &pair
    StreamIdle, StreamIdleUser = authIdle, &pair
    defer {
        oidc.HttpIdle, oidc.HttpIdleUser = nil, nil
        StreamIdle, StreamIdleUser = nil, nil
    }
    issuer: string = mock.Issuer(pair.provider)
    config: oidc.ClientConfig = {issuer = issuer, client_id = "server", client_secret = "s3cret"}

    session: ^AuthSession = new(AuthSession)
    defer free(session)
    testing.expectf(t, AuthSessionService(session, config, "api"), "the service session: %s", session.error)
    testing.expect(t, AuthToken(session) != "" && session.tokens.id_token == "" && session.expires > oidc.NowUnix())
    // a wrong secret is refused, and so is a provider whose service tokens have no subject
    wrong: ^AuthSession = new(AuthSession)
    defer free(wrong)
    testing.expect(t, !AuthSessionService(wrong, {issuer = issuer, client_id = "server", client_secret = "no"}, "api"))
    testing.expect_value(t, wrong.error, "the provider refused the service login")
    pair.provider.options.service_subject = ""
    nameless: ^AuthSession = new(AuthSession)
    defer free(nameless)
    testing.expect(t, !AuthSessionService(nameless, config, "api"))
    testing.expect_value(t, nameless.error, "the service token has no subject")
    pair.provider.options.service_subject = "server@clients"

    // the token ends soon (30 s, renewed inside the last 60): asking again gives another one
    first: string = strings.clone(AuthToken(session), context.temp_allocator)
    time.sleep(1100 * time.Millisecond)
    testing.expect(t, AuthRefresh(session) != first, "a service token that ends soon is replaced")

    response := make([]u8, 8192)
    defer delete(response)
    _, token_view, made := IdentityCreate(server.endpoint, response)
    testing.expect(t, made)
    owner_token: string = strings.clone(string(token_view), context.temp_allocator)
    published: HttpResult = DatabasePublish(server.endpoint, "auth", module, owner_token, response)
    testing.expectf(t, published.ok && published.status == 200, "the module is published: %d %s", published.status, string(published.body))
    arena: runtime.Arena
    allocator: runtime.Allocator = runtime.arena_allocator(&arena)
    defer runtime.arena_destroy(&arena)
    owner := new(Connection)
    service := new(Connection)
    defer { free(owner); free(service) }
    receive := make([]u8, 1 << 16)
    message := make([]u8, 1 << 16)
    service_receive := make([]u8, 1 << 16)
    service_message := make([]u8, 1 << 16)
    defer { delete(receive); delete(message); delete(service_receive); delete(service_message) }
    testing.expect(t, ConnectionOpen(owner, {endpoint = server.endpoint, database = "auth", token = owner_token}, receive, message), owner.error)
    defer ConnectionClose(owner)
    _, greeted := ConnectionWait(owner, isInitial, nil, allocator)
    testing.expect(t, greeted)
    arguments: [256]u8
    writer: Writer = WriterMake(arguments[:])
    WriteString(&writer, issuer)
    WriteString(&writer, "api")
    _ = ConnectionCallReducer(owner, "set_policy", WriterBytes(&writer))
    _, policy_set := ConnectionWait(owner, proc(message: ServerMessage, user: rawptr) -> bool {
        _, is_result := message.(ReducerResult)
        return is_result
    }, nil, allocator)
    testing.expect(t, policy_set, "the policy is set")

    testing.expect(t, ConnectionOpen(service, {endpoint = server.endpoint, database = "auth", token = AuthToken(session), refresh = AuthRefresh, refresh_user = session}, service_receive, service_message), service.error)
    defer ConnectionClose(service)
    _, service_greeted := ConnectionWait(service, isInitial, nil, allocator)
    testing.expect(t, service_greeted, "the service is let in")
    sql: HttpResult = DatabaseSql(server.endpoint, "auth", "SELECT * FROM login", AuthToken(session), response)
    testing.expectf(t, strings.contains(string(sql.body), "server@clients") && strings.contains(string(sql.body), issuer), "the module recorded the service: %s", string(sql.body))
}
