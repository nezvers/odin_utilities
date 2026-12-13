#+build windows, linux, darwin, freebsd, openbsd, netbsd
package oidc_mock

// An OpenID provider of our own, small enough to run inside of a test and stepped by hand (no thread): the discovery document, the keys, the authorization endpoint (it approves at once and sends
// the browser back with a code), the token endpoint (authorization code with PKCE, refresh token, device code), the user info. Tokens are signed with ES256 or RS256, like the ones of a real
// provider, so what is tested is what a provider does: the client of `odin_utilities/oidc`, and a SpacetimeDB server that is asked to trust the issuer (it fetches the discovery document and the keys).
//
//     provider: ^Provider = new(Provider)
//     Start(provider, {client_id = "game", subject = "user-1"})          // listens on 127.0.0.1:<port>; the issuer is provider.issuer
//     oidc.HttpIdle, oidc.HttpIdleUser = Idle, provider                   // the requests of the client step the provider while they wait
//
// `fault` makes it misbehave on purpose (a wrong signature, a wrong audience ...) to see that the client refuses it.

import "core:crypto/ecdsa"
import "core:crypto/hash"
import "core:crypto/rsa"
import "core:encoding/base64"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:time"
import oidc ".."
import "core:os"
import "core:sync"
import "core:testing"
import wait_for "../../timed_wait"

Algorithm :: enum u8 {
    ES256,
    RS256,
}

Fault :: enum u8 {
    NONE,
    BAD_SIGNATURE,          // the ID token is signed with a key that is not in the JWKS
    WRONG_AUDIENCE,
    WRONG_ISSUER,
    WRONG_NONCE,
    EXPIRED,
    HS256,                  // an algorithm that must never be accepted
}

// How the client may present its secret at the token endpoint (a client is registered for one of the two at most providers)
ClientAuth :: enum u8 {
    EITHER,                 // HTTP Basic or the form
    BASIC_ONLY,             // SpacetimeAuth for a client registered with client_secret_basic
    POST_ONLY,              // client_secret_post
    PUBLIC,                 // a public client (SpacetimeAuth `none`): the request must carry NO secret, one that does is `invalid_client`
}

Options :: struct {
    client_secret: string,  // not "": the token endpoint wants this secret (code exchange, refresh, client credentials), `invalid_client` without it
    client_auth: ClientAuth,
    algorithm: Algorithm,
    client_id: string,
    subject: string,
    email: string,
    lifetime: i64,          // seconds of the ID token (0: 600)
    port: int,              // 0: any
    refresh_secret: string, // not "": a refresh needs this client_secret, as at Discord (`invalid_client` without it)
    header_padding: int,    // the user info answer has a header of this many bytes (real providers send kilobytes of headers)
    rotate_refresh: bool,   // a refresh token can be used once: the answer has a new one (providers that rotate), the old one is `invalid_grant`
    userinfo_name: string,  // not "": the user info carries this `name` (the ID token never does, as at Discord)
    service_subject: string, // not "": the service token carries this `sub` (Auth0 names it `<client>@clients`; SpacetimeDB needs a subject to make an identity)
    omit_nonce: bool,       // the ID token has no nonce claim (Discord with a client secret)
    service_secret: string, // not "": the client credentials grant works with this client_secret (a service token without `sub`, audience = the scope), otherwise it is `invalid_client`
}

MAX_CODES :: 8

Code :: struct {
    value: [32]u8,
    value_length: int,
    challenge: [64]u8,
    challenge_length: int,
    nonce: [64]u8,
    nonce_length: int,
    used: bool,
    kind: u8,               // 1 authorization code, 2 refresh token, 3 device code
    polls: int,             // a device code is pending for a few polls
}

Provider :: struct {
    listener: net.TCP_Socket,
    port: int,
    issuer: [48]u8,
    issuer_length: int,
    options: Options,
    es_key: ecdsa.Private_Key,
    rs_key: rsa.Private_Key,
    other_key: ecdsa.Private_Key,       // the key of a wrong signature
    codes: [MAX_CODES]Code,
    fault: Fault,
    failed_authentications: int,        // token requests refused for their client authentication (a test sees the retry)
    requests: int,                      // how many requests were answered (a test can see that the provider was asked)
    authorize_requests: int,
    revocations: int,                   // tokens the client asked to revoke (and that were known)
    nonce_of_last_code: [64]u8,
}

Issuer :: proc(provider: ^Provider) -> string {
    return string(provider.issuer[:provider.issuer_length])
}

Start :: proc(provider: ^Provider, options: Options) -> bool {
    provider^ = {options = options}
    if provider.options.lifetime == 0 { provider.options.lifetime = 600 }
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = options.port})
    if listen_error != nil { return false }
    endpoint, endpoint_error := net.bound_endpoint(listener)
    if endpoint_error != nil { return false }
    net.set_blocking(listener, false)
    provider.listener, provider.port = listener, endpoint.port
    provider.issuer_length = copy(provider.issuer[:], fmt.tprintf("http://127.0.0.1:%d", endpoint.port))
    if options.algorithm == .ES256 {
        if !ecdsa.private_key_generate(&provider.es_key, .SECP256R1) { return false }
    } else {
        if !rsa.private_key_generate(&provider.rs_key, 2048) { return false }
    }
    return ecdsa.private_key_generate(&provider.other_key, .SECP256R1)
}

Stop :: proc(provider: ^Provider) {
    net.close(provider.listener)
}

// For `oidc.HttpIdle`: the provider answers what is waiting
Idle :: proc(user: rawptr) {
    Step(cast(^Provider)user)
}

// Answers the requests that are waiting (one connection per call)
Step :: proc(provider: ^Provider) {
    client, _, accept_error := net.accept_tcp(provider.listener)
    if accept_error != nil { return }
    defer net.close(client)
    // macOS and the BSDs hand out a connection that is non blocking like its listener (Linux and Windows do not): the receive timeout needs a blocking one
    net.set_blocking(client, true)
    net.set_option(client, .Receive_Timeout, 2 * time.Second)
    buffer: [8192]u8
    length: int
    header_end: int = -1
    for length < len(buffer) {
        count, error := net.recv_tcp(client, buffer[length:])
        if count > 0 { length += count }
        if header_end < 0 { header_end = indexOf(buffer[:length], "\r\n\r\n") }
        if header_end >= 0 {
            wanted: int = contentLength(string(buffer[:header_end]))
            if length - (header_end + 4) >= wanted { break }
        }
        if error != nil && error != .Would_Block { break }
        if error == .Would_Block { time.sleep(time.Millisecond) }
        if count == 0 && error == nil { break }
    }
    if header_end < 0 { return }
    provider.requests += 1
    head: string = string(buffer[:header_end])
    body: string = string(buffer[header_end + 4:length])
    first_line: string = head[:strings.index(head, "\r\n")] if strings.contains(head, "\r\n") else head
    parts: []string = strings.split(first_line, " ", context.temp_allocator)
    if len(parts) < 2 { return }
    method, target: string = parts[0], parts[1]
    path: string = target
    query: string
    if question := strings.index_byte(target, '?'); question >= 0 {
        path, query = target[:question], target[question + 1:]
    }
    switch path {
    case "/.well-known/openid-configuration":
        issuer: string = Issuer(provider)
        document: string = fmt.tprintf("{{\"issuer\":\"%s\",\"authorization_endpoint\":\"%s/authorize\",\"token_endpoint\":\"%s/token\",\"jwks_uri\":\"%s/jwks\",\"revocation_endpoint\":\"%s/revoke\",\"end_session_endpoint\":\"%s/logout\",\"userinfo_endpoint\":\"%s/userinfo\",\"device_authorization_endpoint\":\"%s/device\",\"response_types_supported\":[\"code\"],\"id_token_signing_alg_values_supported\":[\"%s\"]}}",
            issuer, issuer, issuer, issuer, issuer, issuer, issuer, issuer, "ES256" if provider.options.algorithm == .ES256 else "RS256")
        respond(client, 200, "application/json", document)
    case "/jwks":
        jwk: [1024]u8
        key_text: string
        if provider.options.algorithm == .ES256 { key_text = oidc.JwkOfEs256(&provider.es_key, "mock-key", jwk[:]) } else { key_text = oidc.JwkOfRs256(&provider.rs_key, "mock-key", jwk[:]) }
        respond(client, 200, "application/json", fmt.tprintf("{{\"keys\":[%s]}}", key_text))
    case "/authorize":
        provider.authorize_requests += 1
        scratch: [512]u8
        redirect: string = strings.clone(oidc.QueryValue(query, "redirect_uri", scratch[:]), context.temp_allocator)
        state: string = strings.clone(oidc.QueryValue(query, "state", scratch[:]), context.temp_allocator)
        nonce: string = strings.clone(oidc.QueryValue(query, "nonce", scratch[:]), context.temp_allocator)
        challenge: string = strings.clone(oidc.QueryValue(query, "code_challenge", scratch[:]), context.temp_allocator)
        if oidc.QueryValue(query, "client_id", scratch[:]) != provider.options.client_id || redirect == "" || oidc.QueryValue(query, "code_challenge_method", scratch[:]) != "S256" {
            respond(client, 400, "text/plain", "bad authorization request")
            return
        }
        code := newCode(provider, 1, challenge, nonce)
        copy(provider.nonce_of_last_code[:], nonce)
        location: string = fmt.tprintf("%s%scode=%s&state=%s", redirect, "&" if strings.contains(redirect, "?") else "?", string(code.value[:code.value_length]), state)
        redirectTo(client, location)
    case "/token":
        token(provider, client, body, head)
    case "/revoke":
        // RFC 7009: the client is authenticated like at the token endpoint; an unknown token is answered 200 too
        if !clientAuthenticated(provider, body, head) {
            provider.failed_authentications += 1
            respond(client, 401, "application/json", `{"error":"invalid_client"}`)
            return
        }
        revoke_scratch: [512]u8
        if code := findCode(provider, oidc.QueryValue(body, "token", revoke_scratch[:]), 2); code != nil {
            code.used = true
            provider.revocations += 1
        }
        respond(client, 200, "application/json", "")
    case "/device":
        code := newCode(provider, 3, "", "")
        respond(client, 200, "application/json", fmt.tprintf("{{\"device_code\":\"%s\",\"user_code\":\"WDJB-MJHT\",\"verification_uri\":\"%s/activate\",\"expires_in\":300,\"interval\":1}}", string(code.value[:code.value_length]), Issuer(provider)))
    case "/userinfo":
        if strings.contains(head, "Bearer access-") {
            if provider.options.userinfo_name != "" {
                respond(client, 200, "application/json", fmt.tprintf("{{\"sub\":\"%s\",\"email\":\"%s\",\"name\":\"%s\"}}", provider.options.subject, provider.options.email, provider.options.userinfo_name), provider.options.header_padding)
            } else {
                respond(client, 200, "application/json", fmt.tprintf("{{\"sub\":\"%s\",\"email\":\"%s\"}}", provider.options.subject, provider.options.email), provider.options.header_padding)
            }
        } else {
            respond(client, 401, "application/json", "{\"error\":\"invalid_token\"}")
        }
    case:
        _ = method
        respond(client, 404, "text/plain", "not found")
    }
}

@(private)
newCode :: proc(provider: ^Provider, kind: u8, challenge: string, nonce: string) -> ^Code {
    slot: int
    for i in 0 ..< MAX_CODES {
        if provider.codes[i].value_length == 0 || provider.codes[i].used {
            slot = i
            break
        }
    }
    code: ^Code = &provider.codes[slot]
    code^ = {kind = kind}
    text: [32]u8
    code.value_length = copy(code.value[:], oidc.RandomText(18, text[:]))
    code.challenge_length = copy(code.challenge[:], challenge)
    code.nonce_length = copy(code.nonce[:], nonce)
    return code
}

// The person ended the session at the provider (or the refresh tokens expired): every refresh token that was handed out is now refused
RevokeRefreshTokens :: proc(provider: ^Provider) {
    for i in 0 ..< MAX_CODES {
        if provider.codes[i].kind == 2 { provider.codes[i].used = true }
    }
}

@(private)
findCode :: proc(provider: ^Provider, value: string, kind: u8) -> ^Code {
    for i in 0 ..< MAX_CODES {
        code: ^Code = &provider.codes[i]
        if code.kind == kind && !code.used && string(code.value[:code.value_length]) == value { return code }
    }
    return nil
}

// Does the request prove the client: the secret in an `Authorization: Basic` header (`id:secret`, each percent encoded, base64) or in the form, as far as `client_auth` allows
@(private)
clientAuthenticated :: proc(provider: ^Provider, form: string, head: string) -> bool {
    wanted: string = provider.options.client_secret
    scratch: [512]u8
    if provider.options.client_auth == .PUBLIC {
        return oidc.QueryValue(form, "client_secret", scratch[:]) == "" && !strings.contains(head, "Authorization: Basic ")
    }
    if wanted == "" { return true }
    if provider.options.client_auth != .BASIC_ONLY && oidc.QueryValue(form, "client_secret", scratch[:]) == wanted { return true }
    if provider.options.client_auth != .POST_ONLY {
        marker: string = "Authorization: Basic "
        at: int = strings.index(head, marker)
        if at >= 0 {
            rest: string = head[at + len(marker):]
            end: int = strings.index_byte(rest, 13)          // the end of the header line (CR)
            if end < 0 { end = len(rest) }
            decoded, error := base64.decode(rest[:end], allocator = context.temp_allocator)
            if error == nil {
                pair: string = string(decoded)
                colon: int = strings.index_byte(pair, ':')
                if colon >= 0 {
                    id_scratch: [128]u8
                    secret_scratch: [128]u8
                    id: string = oidc.QueryValue(fmt.tprintf("v=%s", pair[:colon]), "v", id_scratch[:])
                    secret: string = oidc.QueryValue(fmt.tprintf("v=%s", pair[colon + 1:]), "v", secret_scratch[:])
                    return id == provider.options.client_id && secret == wanted
                }
            }
        }
    }
    return false
}

@(private)
token :: proc(provider: ^Provider, client: net.TCP_Socket, form: string, head: string) {
    scratch: [512]u8
    grant: string = strings.clone(oidc.QueryValue(form, "grant_type", scratch[:]), context.temp_allocator)
    if grant != "urn:ietf:params:oauth:grant-type:device_code" && !clientAuthenticated(provider, form, head) {
        provider.failed_authentications += 1
        respond(client, 401, "application/json", `{"error":"invalid_client","error_description":"client authentication failed"}`)
        return
    }
    switch grant {
    case "authorization_code":
        code := findCode(provider, oidc.QueryValue(form, "code", scratch[:]), 1)
        if code == nil {
            respond(client, 400, "application/json", "{\"error\":\"invalid_grant\",\"error_description\":\"unknown or used code\"}")
            return
        }
        code.used = true
        digest: [32]u8
        hash.hash_bytes_to_buffer(.SHA256, transmute([]u8)oidc.QueryValue(form, "code_verifier", scratch[:]), digest[:])
        challenge: [64]u8
        if oidc.Base64UrlEncode(digest[:], challenge[:]) != string(code.challenge[:code.challenge_length]) {
            respond(client, 400, "application/json", "{\"error\":\"invalid_grant\",\"error_description\":\"PKCE verification failed\"}")
            return
        }
        issue(provider, client, string(code.nonce[:code.nonce_length]))
    case "client_credentials":
        // with `client_secret` the client was authenticated above (Basic or form); with only `service_secret` the secret has to be in the form
        service_allowed: bool = provider.options.client_secret != "" || (provider.options.service_secret != "" && oidc.QueryValue(form, "client_secret", scratch[:]) == provider.options.service_secret)
        if !service_allowed || oidc.QueryValue(form, "client_id", scratch[:]) != provider.options.client_id {
            respond(client, 401, "application/json", "{\"error\":\"invalid_client\"}")
            return
        }
        issueService(provider, client, oidc.QueryValue(form, "scope", scratch[:]))
    case "refresh_token":
        if provider.options.refresh_secret != "" && oidc.QueryValue(form, "client_secret", scratch[:]) != provider.options.refresh_secret {
            respond(client, 401, "application/json", "{\"error\":\"invalid_client\"}")
            return
        }
        code := findCode(provider, oidc.QueryValue(form, "refresh_token", scratch[:]), 2)
        if code == nil {
            respond(client, 400, "application/json", "{\"error\":\"invalid_grant\"}")
            return
        }
        if provider.options.rotate_refresh { code.used = true }
        issue(provider, client, "")
    case "urn:ietf:params:oauth:grant-type:device_code":
        code := findCode(provider, oidc.QueryValue(form, "device_code", scratch[:]), 3)
        if code == nil {
            respond(client, 400, "application/json", "{\"error\":\"expired_token\"}")
            return
        }
        code.polls += 1
        if code.polls < 3 {
            respond(client, 400, "application/json", "{\"error\":\"authorization_pending\"}")
            return
        }
        code.used = true
        issue(provider, client, "")
    case:
        respond(client, 400, "application/json", "{\"error\":\"unsupported_grant_type\"}")
    }
}

@(private)
issue :: proc(provider: ^Provider, client: net.TCP_Socket, nonce: string) {
    now: i64 = oidc.NowUnix()
    issuer: string = Issuer(provider)
    audience: string = provider.options.client_id
    expires: i64 = now + provider.options.lifetime
    switch provider.fault {
    case .WRONG_AUDIENCE: audience = "another-client"
    case .WRONG_ISSUER: issuer = "http://127.0.0.1:1"
    case .EXPIRED: expires = now - 3600
    case .NONE, .BAD_SIGNATURE, .WRONG_NONCE, .HS256:
    }
    shown_nonce: string = "not-the-nonce" if provider.fault == .WRONG_NONCE else nonce
    nonce_claim: string = "" if provider.options.omit_nonce else fmt.tprintf(",\"nonce\":\"%s\"", shown_nonce)
    payload: string = fmt.tprintf("{{\"iss\":\"%s\",\"sub\":\"%s\",\"aud\":\"%s\",\"exp\":%d,\"iat\":%d%s,\"email\":\"%s\"}}", issuer, provider.options.subject, audience, expires, now, nonce_claim, provider.options.email)
    out: [3072]u8
    id_token: string
    switch {
    case provider.fault == .HS256:
        hs: [3072]u8
        id_token = fmt.tprintf("%s.%s.AAAA", oidc.Base64UrlEncode(transmute([]u8)string("{\"alg\":\"HS256\",\"typ\":\"JWT\"}"), hs[:128]), oidc.Base64UrlEncode(transmute([]u8)payload, hs[128:]))
    case provider.fault == .BAD_SIGNATURE:
        id_token = oidc.JwtSignEs256(&provider.other_key, "mock-key", payload, out[:])
    case provider.options.algorithm == .ES256:
        id_token = oidc.JwtSignEs256(&provider.es_key, "mock-key", payload, out[:])
    case:
        id_token = oidc.JwtSignRs256(&provider.rs_key, "mock-key", payload, out[:])
    }
    refresh := newCode(provider, 2, "", "")
    access: [32]u8
    respond(client, 200, "application/json", fmt.tprintf("{{\"token_type\":\"Bearer\",\"expires_in\":%d,\"id_token\":\"%s\",\"access_token\":\"access-%s\",\"refresh_token\":\"%s\"}}", provider.options.lifetime, id_token, oidc.RandomText(12, access[:]), string(refresh.value[:refresh.value_length])))
}

// The access token of a service (client credentials): a JWT without `sub`, the audience is the scope that was asked for, no ID token and no refresh token
@(private)
issueService :: proc(provider: ^Provider, client: net.TCP_Socket, scope: string) {
    now: i64 = oidc.NowUnix()
    lifetime: i64 = provider.options.lifetime if provider.options.lifetime != 0 else 600
    sub_claim: string = fmt.tprintf("\"sub\":\"%s\",", provider.options.service_subject) if provider.options.service_subject != "" else ""
    payload: string = fmt.tprintf("{{%s\"iss\":\"%s\",\"aud\":\"%s\",\"client_id\":\"%s\",\"exp\":%d,\"iat\":%d}}", sub_claim, Issuer(provider), scope, provider.options.client_id, now + lifetime, now)
    out: [3072]u8
    token: string
    if provider.options.algorithm == .ES256 {
        token = oidc.JwtSignEs256(&provider.es_key, "mock-key", payload, out[:])
    } else {
        token = oidc.JwtSignRs256(&provider.rs_key, "mock-key", payload, out[:])
    }
    respond(client, 200, "application/json", fmt.tprintf("{{\"token_type\":\"Bearer\",\"expires_in\":%d,\"access_token\":\"%s\"}}", lifetime, token))
}

@(private)
respond :: proc(client: net.TCP_Socket, status: int, content_type: string, body: string, padding: int = 0) {
    // `padding`: a header of that many bytes (real providers send kilobytes of headers: CDN, cookies, security policies)
    extra: string = fmt.tprintf("X-Padding: %s\r\n", strings.repeat("a", padding, context.temp_allocator)) if padding > 0 else ""
    head: string = fmt.tprintf("HTTP/1.1 %d X\r\nContent-Type: %s\r\nContent-Length: %d\r\n%sConnection: close\r\n\r\n", status, content_type, len(body), extra)
    net.send_tcp(client, transmute([]u8)head)
    net.send_tcp(client, transmute([]u8)body)
}

@(private)
redirectTo :: proc(client: net.TCP_Socket, location: string) {
    head: string = fmt.tprintf("HTTP/1.1 302 Found\r\nLocation: %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", location)
    net.send_tcp(client, transmute([]u8)head)
}

@(private)
indexOf :: proc(bytes: []u8, needle: string) -> int {
    if len(bytes) < len(needle) { return -1 }
    for i in 0 ..< len(bytes) - len(needle) + 1 {
        if string(bytes[i:i + len(needle)]) == needle { return i }
    }
    return -1
}

@(private)
contentLength :: proc(head: string) -> int {
    rest: string = head
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(strings.to_lower(line, context.temp_allocator), "content-length:") {
            value: int
            for c in strings.trim_space(line[15:]) { value = value * 10 + int(c - '0') }
            return value
        }
    }
    return 0
}

// ============================================================ tests

// The client of oidc against the provider of this package, in one thread: the waits of a request step the provider and the login (that is what the person's browser would do).

@(private = "file")
Pair :: struct {
    provider: ^Provider,
    login: ^oidc.Login,
}

@(private = "file")
idle :: proc(user: rawptr) {
    pair: ^Pair = cast(^Pair)user
    Step(pair.provider)
    if pair.login != nil && pair.login.state == .WAITING && !pair.login.busy { oidc.LoginPoll(pair.login) }
}

// The three tests below set the global hook: one at a time
tests_lock: sync.Mutex

@(private = "file")
withProvider :: proc(options: Options, fault: Fault, pair: ^Pair) -> bool {
    pair.provider = new(Provider)
    if !Start(pair.provider, options) { return false }
    pair.provider.fault = fault
    pair.login = new(oidc.Login)
    oidc.HttpIdle, oidc.HttpIdleUser = idle, pair
    return true
}

@(private = "file")
without :: proc(pair: ^Pair) {
    oidc.HttpIdle, oidc.HttpIdleUser = nil, nil
    Stop(pair.provider)
    free(pair.provider)
    free(pair.login)
}

// What the browser does: open the login page, follow its redirect back to the program
@(private = "file")
browse :: proc(t: ^testing.T, login: ^oidc.Login) -> (status: int, page: string) {
    buffer: [4096]u8
    first, ok := oidc.Request(oidc.LoginUrl(login), "GET", nil, nil, buffer[:])
    testing.expect(t, ok && first.status == 302 && first.location != "", "the provider sends the browser back")
    if !ok || first.location == "" { return 0, "" }
    location: string = strings.clone(first.location, context.temp_allocator)
    callback: [4096]u8
    second, second_ok := oidc.Request(location, "GET", nil, nil, callback[:])
    testing.expect(t, second_ok, "the program answers the browser")
    return second.status, strings.clone(string(second.body), context.temp_allocator)
}

@(test)
test_a_login_with_es256 :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-1", email = "a@b.c"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    login: ^oidc.Login = pair.login
    testing.expect(t, oidc.LoginBegin(login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(login))
    testing.expect(t, strings.contains(oidc.LoginUrl(login), "code_challenge_method=S256") && strings.contains(oidc.LoginUrl(login), "scope=openid%20profile%20email"), "PKCE and the scopes are asked")
    status, page := browse(t, login)
    testing.expect_value(t, login.state, oidc.LoginState.DONE)
    testing.expectf(t, login.state == .DONE, "the login: %s", oidc.LoginError(login))
    // what the person sees in the browser says what the program found out, after it found out
    testing.expect_value(t, status, 200)
    for part in ([]string{"Login verified", "Issuer: " , Issuer(pair.provider), "Subject: user-1"}) {
        testing.expectf(t, strings.contains(page, part), "the page has %q: %s", part, page)
    }
    testing.expect(t, !strings.contains(page, login.tokens.id_token), "the page never shows the token")
    testing.expect_value(t, login.claims.subject, "user-1")
    testing.expect_value(t, login.claims.issuer, Issuer(pair.provider))
    testing.expect(t, login.tokens.refresh_token != "" && login.tokens.access_token != "", "the other tokens came too")

    // the user info with the access token
    info_buffer: [1024]u8
    info, info_ok := oidc.Userinfo(&login.metadata, login.tokens.access_token, info_buffer[:])
    testing.expect(t, info_ok && strings.contains(info, "a@b.c"), "user info")

    // a refresh gives a new ID token that verifies too
    refreshed: ^oidc.Tokens = new(oidc.Tokens)
    defer free(refreshed)
    testing.expect(t, oidc.Refresh(&login.metadata, login.config, login.tokens.refresh_token, refreshed), refreshed.error)
    scratch: [1024]u8
    claims, error := oidc.JwtVerify(refreshed.id_token, &login.keys, {issuer = Issuer(pair.provider), audience = "game"}, scratch[:])
    testing.expect_value(t, error, oidc.VerifyError.NONE)
    testing.expect_value(t, claims.subject, "user-1")
    // the used refresh token is not good again
    again: ^oidc.Tokens = new(oidc.Tokens)
    defer free(again)
    testing.expect(t, oidc.Refresh(&login.metadata, login.config, "not-a-token", again) == false && again.error == "invalid_grant")
}

@(test)
test_a_login_with_rs256 :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .RS256, client_id = "game", subject = "user-2"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    login: ^oidc.Login = pair.login
    testing.expect(t, oidc.LoginBegin(login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(login))
    browse(t, login)
    testing.expectf(t, login.state == .DONE, "the login: %s", oidc.LoginError(login))
    testing.expect_value(t, login.claims.subject, "user-2")
}

@(test)
test_a_provider_that_cheats_is_refused :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    for fault in ([]Fault{.BAD_SIGNATURE, .WRONG_AUDIENCE, .WRONG_ISSUER, .WRONG_NONCE, .EXPIRED, .HS256}) {
        pair: Pair
        if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-1"}, fault, &pair) { testing.fail_now(t, "the provider does not start") }
        login: ^oidc.Login = pair.login
        testing.expect(t, oidc.LoginBegin(login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(login))
        status, page := browse(t, login)
        testing.expectf(t, login.state == .FAILED && strings.contains(oidc.LoginError(login), "not accepted"), "%v is refused: %v %s", fault, login.state, oidc.LoginError(login))
        // the browser is not told "signed in" for a login that the program refused
        testing.expectf(t, status == 400 && strings.contains(page, "Login failed") && strings.contains(page, "not accepted"), "%v: the page says it failed: %d %s", fault, status, page)
        testing.expectf(t, !strings.contains(page, "Login verified") && !strings.contains(page, "Signed in"), "%v: the page does not claim a login", fault)
        without(&pair)
    }
}

@(test)
test_the_redirect_is_checked :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-1"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    login: ^oidc.Login = pair.login
    testing.expect(t, oidc.LoginBegin(login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(login))
    // a request with the wrong state (a page of another site that sends the person here) does not end the login
    buffer: [2048]u8
    forged, ok := oidc.Request(fmt.tprintf("http://127.0.0.1:%d/callback?code=evil&state=wrong", login.port), "GET", nil, nil, buffer[:])
    testing.expect(t, ok && forged.status == 400)
    testing.expect_value(t, login.state, oidc.LoginState.WAITING)
    // the page tells the person what is wrong, and the login remembers what the browser sent (the tool shows it)
    testing.expect(t, strings.contains(string(forged.body), "older attempt"), "the page explains the stale tab")
    testing.expect_value(t, login.rejected_count, 1)
    testing.expect_value(t, string(login.rejected[:login.rejected_length]), "code=<4 characters>&state=wrong")      // the one-time code is never kept
    // a path that is not the callback
    other, other_ok := oidc.Request(fmt.tprintf("http://127.0.0.1:%d/favicon.ico", login.port), "GET", nil, nil, buffer[:])
    testing.expect(t, other_ok && other.status == 404)
    testing.expect_value(t, login.state, oidc.LoginState.WAITING)
    // the provider says no
    refused, refused_ok := oidc.Request(fmt.tprintf("http://127.0.0.1:%d/callback?error=access_denied&state=x", login.port), "GET", nil, nil, buffer[:])
    _ = refused
    testing.expect(t, refused_ok)
    // (a state that is not ours is ignored even then: the login still waits)
    testing.expect_value(t, login.state, oidc.LoginState.WAITING)
    browse(t, login)
    testing.expect_value(t, login.state, oidc.LoginState.DONE)
}

@(test)
test_a_provider_that_says_no_ends_the_login :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-1"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    login: ^oidc.Login = pair.login
    testing.expect(t, oidc.LoginBegin(login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(login))
    buffer: [2048]u8
    _, ok := oidc.Request(fmt.tprintf("http://127.0.0.1:%d/callback?error=access_denied&state=%s", login.port, string(login.state_value[:login.state_length])), "GET", nil, nil, buffer[:])
    testing.expect(t, ok)
    testing.expect_value(t, login.state, oidc.LoginState.FAILED)
    testing.expect(t, strings.contains(oidc.LoginError(login), "access_denied"))
}

@(test)
test_pkce_protects_the_code :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-1"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    metadata: ^oidc.Metadata = new(oidc.Metadata)
    defer free(metadata)
    testing.expect(t, oidc.Discover(Issuer(pair.provider), metadata))
    // a code that was stolen is no use without the verifier
    verifier_buffer, challenge_buffer: [64]u8
    verifier: string = oidc.PkceVerifier(verifier_buffer[:])
    challenge: string = oidc.PkceChallenge(verifier, challenge_buffer[:])
    buffer: [2048]u8
    authorize: string = fmt.tprintf("%s?response_type=code&client_id=game&redirect_uri=http%%3A%%2F%%2F127.0.0.1%%3A9%%2Fcb&state=s&nonce=n&code_challenge=%s&code_challenge_method=S256", metadata.authorization_endpoint, challenge)
    response, ok := oidc.Request(authorize, "GET", nil, nil, buffer[:])
    testing.expect(t, ok && response.status == 302)
    start: int = strings.index(response.location, "code=") + 5
    code: string = strings.clone(response.location[start:strings.index_byte(response.location[start:], '&') + start], context.temp_allocator)
    tokens: ^oidc.Tokens = new(oidc.Tokens)
    defer free(tokens)
    testing.expect(t, !oidc.ExchangeCode(metadata, {client_id = "game"}, code, "not-the-verifier", "http://127.0.0.1:9/cb", tokens))
    testing.expect_value(t, tokens.error, "invalid_grant")
    // and the code is used up even when the thief failed: the person has to sign in again
    testing.expect(t, !oidc.ExchangeCode(metadata, {client_id = "game"}, code, verifier, "http://127.0.0.1:9/cb", tokens))
}

@(test)
test_the_device_flow :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-3"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    metadata: ^oidc.Metadata = new(oidc.Metadata)
    defer free(metadata)
    testing.expect(t, oidc.Discover(Issuer(pair.provider), metadata))
    device: ^oidc.DeviceCode = new(oidc.DeviceCode)
    defer free(device)
    testing.expect(t, oidc.DeviceStart(metadata, {client_id = "game"}, device))
    testing.expect_value(t, device.user_code, "WDJB-MJHT")
    tokens: ^oidc.Tokens = new(oidc.Tokens)
    defer free(tokens)
    state: oidc.DevicePollState
    for deadline := wait_for.DeadlineStart(24); !wait_for.DeadlineExpired(&deadline); {
        state = oidc.DevicePoll(metadata, {client_id = "game"}, device, tokens)
        if state != .PENDING { break }
        time.sleep(20 * time.Millisecond)
    }
    testing.expect_value(t, state, oidc.DevicePollState.DONE)
    testing.expect(t, tokens.id_token != "")
}

// GitHub has no discovery document: the endpoints are written by hand (`PresetMetadataGithub`). The same has to work against a provider that is not discovered: the device flow and the user lookup
// with a `Metadata` that was filled in by hand, and no keys at all (the access token is not checked here, the provider is asked who it belongs to).
@(test)
test_a_provider_without_discovery_works_through_the_device_flow :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-4"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    base: string = Issuer(pair.provider)
    metadata: ^oidc.Metadata = new(oidc.Metadata)
    defer free(metadata)
    metadata.issuer = base
    metadata.device_authorization_endpoint = fmt.tprintf("%s/device", base)
    metadata.token_endpoint = fmt.tprintf("%s/token", base)
    metadata.userinfo_endpoint = fmt.tprintf("%s/userinfo", base)
    config: oidc.ClientConfig = oidc.PresetConfig(.GITHUB, "game")
    device: ^oidc.DeviceCode = new(oidc.DeviceCode)
    tokens: ^oidc.Tokens = new(oidc.Tokens)
    defer { free(device); free(tokens) }
    testing.expect(t, oidc.DeviceStart(metadata, config, device))
    testing.expect_value(t, device.user_code, "WDJB-MJHT")
    state: oidc.DevicePollState
    for deadline := wait_for.DeadlineStart(24); !wait_for.DeadlineExpired(&deadline); {
        state = oidc.DevicePoll(metadata, config, device, tokens)
        if state != .PENDING { break }
        time.sleep(20 * time.Millisecond)
    }
    testing.expect_value(t, state, oidc.DevicePollState.DONE)
    testing.expect(t, tokens.access_token != "")
    info: [2048]u8
    text, ok := oidc.Userinfo(metadata, tokens.access_token, info[:])
    testing.expect(t, ok)
    subject, found := oidc.JsonString(text, "sub")
    testing.expect(t, found)
    testing.expect_value(t, subject, "user-4")
    // a token that the provider did not make is not accepted by it
    _, forged := oidc.Userinfo(metadata, "not-a-token", info[:])
    testing.expect(t, !forged, "the lookup of an unknown token fails")
}

// Discord refuses a refresh without the client secret (`invalid_client`) although the login itself needs none: the client has to report it, and succeed with the secret
@(test)
test_a_refresh_that_needs_the_secret :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .RS256, client_id = "game", subject = "user-5", refresh_secret = "s3cret"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    config: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game"}
    testing.expect(t, oidc.LoginBegin(pair.login, config), oidc.LoginError(pair.login))
    browse(t, pair.login)
    testing.expect_value(t, pair.login.state, oidc.LoginState.DONE)
    refresh: string = strings.clone(pair.login.tokens.refresh_token, context.temp_allocator)
    refreshed: ^oidc.Tokens = new(oidc.Tokens)
    defer free(refreshed)
    testing.expect(t, !oidc.Refresh(&pair.login.metadata, config, refresh, refreshed), "no secret: refused")
    testing.expect_value(t, refreshed.error, "invalid_client")
    config.client_secret = "wrong"
    testing.expect(t, !oidc.Refresh(&pair.login.metadata, config, refresh, refreshed), "a wrong secret: refused")
    config.client_secret = "s3cret"
    testing.expect(t, oidc.Refresh(&pair.login.metadata, config, refresh, refreshed), refreshed.error)
    testing.expect(t, refreshed.id_token != "")
}

// The client credentials grant (a program that is not a person): the access token is a JWT of the provider without `sub`, the audience is the scope, and it is checked like any other token
@(test)
test_the_client_credentials_grant :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    for algorithm in ([]Algorithm{.ES256, .RS256}) {
        pair: Pair
        if !withProvider({algorithm = algorithm, client_id = "server", subject = "unused", service_secret = "s3cret"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
        defer without(&pair)
        metadata: ^oidc.Metadata = new(oidc.Metadata)
        keys: ^oidc.KeySet = new(oidc.KeySet)
        tokens: ^oidc.Tokens = new(oidc.Tokens)
        defer { free(metadata); free(keys); free(tokens) }
        issuer: string = Issuer(pair.provider)
        testing.expect(t, oidc.Discover(issuer, metadata))
        testing.expect(t, oidc.FetchKeys(metadata, keys))

        testing.expectf(t, oidc.ClientCredentials(metadata, {client_id = "server", client_secret = "s3cret"}, "api", tokens), "the token: %s", tokens.error)
        testing.expect(t, tokens.access_token != "" && tokens.id_token == "" && tokens.refresh_token == "", "an access token and nothing else")
        scratch: [2048]u8
        claims, error := oidc.JwtVerify(tokens.access_token, keys, {issuer = issuer, audience = "api", allow_no_subject = true}, scratch[:])
        testing.expectf(t, error == .NONE, "the service token verifies: %s", oidc.VerifyErrorText(error))
        testing.expect_value(t, claims.subject, "")
        client_id, has_client := oidc.JsonString(claims.payload, "client_id")
        testing.expect(t, has_client)
        testing.expect_value(t, client_id, "server")
        // a token without `sub` is not a login unless it is allowed, another audience is refused, a changed byte breaks the signature
        _, error = oidc.JwtVerify(tokens.access_token, keys, {issuer = issuer, audience = "api"}, scratch[:])
        testing.expect_value(t, error, oidc.VerifyError.MALFORMED)
        _, error = oidc.JwtVerify(tokens.access_token, keys, {audience = "other-api", allow_no_subject = true}, scratch[:])
        testing.expect_value(t, error, oidc.VerifyError.AUDIENCE)
        changed: [2048]u8
        copy(changed[:], tokens.access_token)
        last: int = len(tokens.access_token) - 4
        changed[last] = 'A' if changed[last] != 'A' else 'B'
        _, error = oidc.JwtVerify(string(changed[:len(tokens.access_token)]), keys, {allow_no_subject = true}, scratch[:])
        testing.expect_value(t, error, oidc.VerifyError.SIGNATURE)

        // the secret is the proof: without it, with a wrong one, or for another client the provider says no
        testing.expect(t, !oidc.ClientCredentials(metadata, {client_id = "server"}, "api", tokens))
        testing.expect_value(t, tokens.error, "invalid_client")
        testing.expect(t, !oidc.ClientCredentials(metadata, {client_id = "server", client_secret = "wrong"}, "api", tokens))
        testing.expect(t, !oidc.ClientCredentials(metadata, {client_id = "someone-else", client_secret = "s3cret"}, "api", tokens))
    }
}

// Discord keeps the name out of the ID token: the page of the browser and `LoginDisplayName` find it in the user info; without it the page says so
@(test)
test_the_name_of_the_person_is_found_where_the_provider_keeps_it :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-8", userinfo_name = "Ada Lovelace"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    testing.expect(t, oidc.LoginBegin(pair.login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(pair.login))
    status, page := browse(t, pair.login)
    testing.expect_value(t, status, 200)
    testing.expect(t, strings.contains(page, "Name: Ada Lovelace"), page)
    name, found := oidc.LoginDisplayName(pair.login)
    testing.expect(t, found)
    testing.expect_value(t, name, "Ada Lovelace")
    testing.expect(t, strings.contains(oidc.LoginUserinfo(pair.login), "user-8"))

    // no name anywhere: not found, and the page says so instead of inventing one
    other: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-9"}, .NONE, &other) { testing.fail_now(t, "the provider does not start") }
    defer without(&other)
    testing.expect(t, oidc.LoginBegin(other.login, {issuer = Issuer(other.provider), client_id = "game"}), oidc.LoginError(other.login))
    _, other_page := browse(t, other.login)
    testing.expect(t, strings.contains(other_page, "Name: (none in the token)"), other_page)
    _, other_found := oidc.LoginDisplayName(other.login)
    testing.expect(t, !other_found)
}

// Real providers answer with kilobytes of headers (Discord: about 2 KB with the CDN's): the user info must still be read, and the name found. (The first version of the login kept 2 KB for the whole answer and
// found no name at Discord.)
@(test)
test_the_user_info_is_read_when_the_answer_has_big_headers :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .RS256, client_id = "game", subject = "user-10", userinfo_name = "Grace Hopper", header_padding = 5000}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    testing.expect(t, oidc.LoginBegin(pair.login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(pair.login))
    status, page := browse(t, pair.login)
    testing.expect_value(t, status, 200)
    testing.expect_value(t, pair.login.state, oidc.LoginState.DONE)       // the login itself does not depend on it
    name, found := oidc.LoginDisplayName(pair.login)
    testing.expect(t, found, "the name is found although the answer has 5 KB of headers")
    testing.expect_value(t, name, "Grace Hopper")
    testing.expect(t, strings.contains(page, "Name: Grace Hopper"), page)
}

// A client with a secret (SpacetimeAuth, Discord's refresh): the secret goes in HTTP Basic first and in the form when the provider refuses that, for the code exchange, the refresh and the client credentials.
// Found with a real SpacetimeAuth client: the secret in the form only was `invalid_client`.
@(test)
test_the_client_secret_is_sent_the_way_the_provider_wants :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    // a secret with characters that need encoding in both ways of sending it (the colon of Basic, `&` and `+` of a form)
    secret: string = "p@ss:w/rd+&%é d"
    cases := [?]struct { auth: ClientAuth, retries: int, used: oidc.ClientAuthUsed }{{.EITHER, 0, .BASIC}, {.BASIC_ONLY, 0, .BASIC}, {.POST_ONLY, 1, .FORM}, {.PUBLIC, 2, .WITHOUT_SECRET}}
    for item in cases {
        pair: Pair
        if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-11", client_secret = secret, client_auth = item.auth, service_secret = secret}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
        config: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game", client_secret = secret}
        testing.expect(t, oidc.LoginBegin(pair.login, config), oidc.LoginError(pair.login))
        browse(t, pair.login)
        testing.expectf(t, pair.login.state == .DONE, "%v: the code is exchanged: %s", item.auth, oidc.LoginError(pair.login))
        testing.expectf(t, pair.provider.failed_authentications == item.retries, "%v: %d refused before it worked", item.auth, pair.provider.failed_authentications)
        testing.expect_value(t, pair.login.tokens.client_auth, item.used)

        refreshed: ^oidc.Tokens = new(oidc.Tokens)
        defer free(refreshed)
        refresh: string = strings.clone(pair.login.tokens.refresh_token, context.temp_allocator)
        testing.expectf(t, oidc.Refresh(&pair.login.metadata, config, refresh, refreshed), "%v: the refresh: %s", item.auth, refreshed.error)
        service: ^oidc.Tokens = new(oidc.Tokens)
        defer free(service)
        if item.auth != .PUBLIC {          // a public client has no client credentials grant (that is for a client with a secret)
            testing.expectf(t, oidc.ClientCredentials(&pair.login.metadata, config, "api", service), "%v: client credentials: %s", item.auth, service.error)
        }
        without(&pair)
    }

    // a wrong secret fails both ways and says so; no secret at all fails too
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-11", client_secret = "right"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    wrong: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game", client_secret = "wrong"}
    testing.expect(t, oidc.LoginBegin(pair.login, wrong), oidc.LoginError(pair.login))
    browse(t, pair.login)
    testing.expect_value(t, pair.login.state, oidc.LoginState.FAILED)
    testing.expect(t, strings.contains(oidc.LoginError(pair.login), "invalid_client"), oidc.LoginError(pair.login))
    testing.expect_value(t, pair.provider.failed_authentications, 3)             // Basic, the form, then without a secret: none of it is right
    anonymous: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game"}
    other: ^oidc.Login = new(oidc.Login)
    defer free(other)
    original: ^oidc.Login = pair.login
    testing.expect(t, oidc.LoginBegin(other, anonymous), oidc.LoginError(other))
    pair.login = other                                  // the idle hook polls the login of the pair
    browse(t, other)
    pair.login = original                               // `without` frees it
    testing.expect_value(t, other.state, oidc.LoginState.FAILED)
    testing.expect_value(t, pair.provider.failed_authentications, 4)             // one try: there is no secret to send another way
}

// A login of a public client (no secret) does not send any client authentication: nothing to retry
@(test)
test_a_public_client_sends_no_secret :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-12"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    testing.expect(t, oidc.LoginBegin(pair.login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(pair.login))
    browse(t, pair.login)
    testing.expect_value(t, pair.login.state, oidc.LoginState.DONE)
    testing.expect_value(t, pair.provider.failed_authentications, 0)
}

// A login that is cancelled: the port is closed (a second login can use it), the state says so, and a later poll does not bring it back
@(test)
test_a_cancelled_login_closes_its_port :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-6"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    config: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game", redirect_port = 48911}
    testing.expect(t, oidc.LoginBegin(pair.login, config), oidc.LoginError(pair.login))
    testing.expect_value(t, pair.login.state, oidc.LoginState.WAITING)
    // the port is taken while it waits
    other: ^oidc.Login = new(oidc.Login)
    defer free(other)
    testing.expect(t, !oidc.LoginBegin(other, config), "the same port cannot be used twice")
    oidc.LoginCancel(pair.login)
    testing.expect_value(t, pair.login.state, oidc.LoginState.CANCELLED)
    testing.expect_value(t, oidc.LoginPoll(pair.login), oidc.LoginState.CANCELLED)
    // and it is free again
    testing.expect(t, oidc.LoginBegin(other, config), oidc.LoginError(other))
    oidc.LoginCancel(other)
    // cancelling twice, or a login that never began, is harmless
    oidc.LoginCancel(other)
    idle: oidc.Login
    oidc.LoginCancel(&idle)
    testing.expect_value(t, idle.state, oidc.LoginState.IDLE)
}

// The address of the login goes to the opener as one argument
@(test)
test_the_login_address_is_given_to_the_opener :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-7"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    testing.expect(t, oidc.LoginBegin(pair.login, {issuer = Issuer(pair.provider), client_id = "game"}), oidc.LoginError(pair.login))
    defer oidc.LoginCancel(pair.login)
    @(static) last: string
    last = ""
    oidc.BrowserLauncher = proc(command: []string) -> bool {
        last = command[len(command) - 1]
        return true
    }
    defer oidc.BrowserLauncher = nil
    testing.expect(t, oidc.LoginOpenBrowser(pair.login))
    // the address of a login is long: on Windows it reaches the browser through a shortcut file (explorer cuts an address after 259 characters), elsewhere it is the argument itself
    when ODIN_OS == .Windows {
        testing.expect(t, strings.has_suffix(last, ".url"))
        data, read_ok := readShortcut(last)
        testing.expect(t, read_ok)
        testing.expect(t, strings.contains(string(data), oidc.LoginUrl(pair.login)), "the shortcut holds the whole address")
        testing.expect(t, strings.contains(string(data), "code_challenge_method=S256"), "including its end")
        oidc.BrowserShortcutRemove(last)
    } else {
        testing.expect_value(t, last, oidc.LoginUrl(pair.login))
    }
}

// Revocation (RFC 7009) and the end session address: after `Revoke` the refresh token is refused, the user info is read into a struct, a provider without the endpoint says no
@(test)
test_revoking_a_refresh_token_and_the_end_session_address :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-9", email = "a@b.c", userinfo_name = "Ada"}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    config: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game"}
    testing.expect(t, oidc.LoginBegin(pair.login, config), oidc.LoginError(pair.login))
    browse(t, pair.login)
    testing.expect_value(t, pair.login.state, oidc.LoginState.DONE)
    metadata: ^oidc.Metadata = &pair.login.metadata
    testing.expect(t, metadata.revocation_endpoint != "")
    refresh: string = strings.clone(pair.login.tokens.refresh_token, context.temp_allocator)
    renewed: ^oidc.Tokens = new(oidc.Tokens)
    defer free(renewed)
    testing.expect(t, oidc.Refresh(metadata, config, refresh, renewed), renewed.error)
    testing.expect(t, oidc.Revoke(metadata, config, refresh, "refresh_token"))
    testing.expect_value(t, pair.provider.revocations, 1)
    testing.expect(t, !oidc.Refresh(metadata, config, refresh, renewed), "a revoked token is refused")
    testing.expect(t, oidc.Revoke(metadata, config, refresh, "refresh_token"), "revoking twice is no error")
    // the person is named from the user info into a struct
    info: [4096]u8
    text, got := oidc.Userinfo(metadata, pair.login.tokens.access_token, info[:])
    testing.expect(t, got)
    fields, parsed := oidc.UserinfoParse(text)
    testing.expect(t, parsed)
    testing.expect_value(t, fields.subject, "user-9")
    testing.expect_value(t, fields.name, "Ada")
    testing.expect_value(t, fields.email, "a@b.c")
    // the end session address carries the hint and the way back, encoded
    out: [1024]u8
    address: string = oidc.EndSessionUrl(metadata, "a.b.c", "http://127.0.0.1:1/back", out[:])
    testing.expect(t, strings.has_suffix(address, "/logout?id_token_hint=a.b.c&post_logout_redirect_uri=http%3A%2F%2F127.0.0.1%3A1%2Fback"), address)
    // no endpoint: nothing
    none: oidc.Metadata
    testing.expect(t, !oidc.Revoke(&none, config, refresh))
    testing.expect_value(t, oidc.EndSessionUrl(&none, "x", "", out[:]), "")
}

// A provider that leaves the nonce out (Discord with a client secret): refused unless the config says `nonce_optional`; a WRONG nonce is refused either way
@(test)
test_a_token_without_a_nonce_needs_nonce_optional :: proc(t: ^testing.T) {
    sync.mutex_lock(&tests_lock)
    defer sync.mutex_unlock(&tests_lock)
    for optional in ([]bool{false, true}) {
        pair: Pair
        if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-3", omit_nonce = true}, .NONE, &pair) { testing.fail_now(t, "the provider does not start") }
        defer without(&pair)
        config: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game", nonce_optional = optional}
        testing.expect(t, oidc.LoginBegin(pair.login, config), oidc.LoginError(pair.login))
        browse(t, pair.login)
        testing.expect_value(t, pair.login.state, oidc.LoginState.DONE if optional else oidc.LoginState.FAILED)
    }
    pair: Pair
    if !withProvider({algorithm = .ES256, client_id = "game", subject = "user-3"}, .WRONG_NONCE, &pair) { testing.fail_now(t, "the provider does not start") }
    defer without(&pair)
    config: oidc.ClientConfig = {issuer = Issuer(pair.provider), client_id = "game", nonce_optional = true}
    testing.expect(t, oidc.LoginBegin(pair.login, config), oidc.LoginError(pair.login))
    browse(t, pair.login)
    testing.expect_value(t, pair.login.state, oidc.LoginState.FAILED)
}

// The shortcut file that the Windows browser launcher writes (a procedure of its own, so `core:os` is used on every system the file builds for)
readShortcut :: proc(path: string) -> (data: []u8, ok: bool) {
    bytes, error := os.read_entire_file(path, context.temp_allocator)
    return bytes, error == nil
}
