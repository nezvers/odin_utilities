#+build windows, linux, darwin, freebsd, openbsd, netbsd
package oidc

// The keys of a provider for a program that checks many tokens (a server, a game that verifies every player): fetched once, kept for `max_age`, and fetched again when a token does not fit the keys
// that are held, because a provider rotates its keys and a token signed with the new one arrives before the cache expires.
//
//     cache: KeyCache                                              // zero value: one hour, 30 seconds between refetches, `FetchKeys`
//     claims, error := KeyCacheVerify(&cache, &metadata, token, {issuer = iss, audience = client}, scratch[:])
//
// A token that is not signed by a held key (`NO_KEY`, `SIGNATURE`) makes one new fetch and one more check; that is how a rotation is followed. The refetch is not done more often than `min_gap`
// whatever arrives, so a flood of forged tokens cannot make the program hammer the provider. A fetch that fails keeps the keys that are held (a provider that is down for a minute does not log
// everybody out): the answer is then the one of the old keys.
//
// Limits: one provider per cache (the keys are the ones of `metadata.jwks_uri`), no thread safety (one cache per thread, or the caller locks), a key that the provider withdrew stays valid for up
//     to `max_age` (a program that must react at once calls `KeyCacheClear`), the time is the monotonic clock of the program, not the `Cache-Control` of the provider.

import "core:time"
import "core:crypto/ecdsa"
import "core:fmt"
import "core:testing"

KEY_CACHE_MAX_AGE_DEFAULT :: time.Hour
KEY_CACHE_MIN_GAP_DEFAULT :: 30 * time.Second

KeyCache :: struct {
    keys: KeySet,
    loaded: bool,
    fetched: time.Tick,                 // when the held keys came
    last_attempt: time.Tick,            // the last fetch, successful or not: `min_gap` counts from it
    attempted: bool,
    max_age: time.Duration,             // 0: KEY_CACHE_MAX_AGE_DEFAULT
    min_gap: time.Duration,             // 0: KEY_CACHE_MIN_GAP_DEFAULT
    fetch: proc(user: rawptr, metadata: ^Metadata, keys: ^KeySet) -> bool,    // nil: `FetchKeys`; a test or a program with its own transport puts its own
    user: rawptr,
    fetches: int,                       // how many fetches were made (successful or not), for the program that wants to show or test it
}

// Forgets the keys: the next check fetches them
KeyCacheClear :: proc(cache: ^KeyCache) {
    cache.loaded = false
    cache.keys = {}
}

// Checks a token with the held keys; fetches them when they are missing or too old, and once more when the token does not fit them. The result is the one of `JwtVerify`; `NO_KEY` is also the answer when
// there are no keys at all and they could not be fetched.
KeyCacheVerify :: proc(cache: ^KeyCache, metadata: ^Metadata, token: string, options: VerifyOptions, scratch: []u8) -> (claims: JwtClaims, error: VerifyError) {
    max_age: time.Duration = cache.max_age if cache.max_age > 0 else KEY_CACHE_MAX_AGE_DEFAULT
    if !cache.loaded || time.tick_since(cache.fetched) > max_age {
        keyCacheFetch(cache, metadata)                      // a failure keeps what is held (and loaded stays what it was)
        if !cache.loaded { return {}, .NO_KEY }
    }
    claims, error = JwtVerify(token, &cache.keys, options, scratch)
    if error != .NO_KEY && error != .SIGNATURE { return }
    min_gap: time.Duration = cache.min_gap if cache.min_gap > 0 else KEY_CACHE_MIN_GAP_DEFAULT
    if cache.attempted && time.tick_since(cache.last_attempt) < min_gap { return }
    if keyCacheFetch(cache, metadata) { claims, error = JwtVerify(token, &cache.keys, options, scratch) }
    return
}

// One fetch into a fresh set that replaces the held one only when it worked and holds a key
@(private)
keyCacheFetch :: proc(cache: ^KeyCache, metadata: ^Metadata) -> bool {
    cache.fetches += 1
    cache.attempted = true
    cache.last_attempt = time.tick_now()
    fresh: ^KeySet = new(KeySet, context.temp_allocator)
    ok: bool = cache.fetch(cache.user, metadata, fresh) if cache.fetch != nil else FetchKeys(metadata, fresh)
    if !ok || fresh.count == 0 { return false }
    cache.keys = fresh^
    cache.loaded = true
    cache.fetched = time.tick_now()
    return true
}

// ============================================================ tests

// The cache with a provider that is a procedure: the JWKS it serves is what the test says, and it counts how often it was asked.

@(private = "file")
Provider :: struct {
    jwks: [2048]u8,
    jwks_length: int,
    fail: bool,
    asked: int,
}

@(private = "file")
serve :: proc(user: rawptr, metadata: ^Metadata, keys: ^KeySet) -> bool {
    provider: ^Provider = cast(^Provider)user
    provider.asked += 1
    if provider.fail { return false }
    return JwksParse(string(provider.jwks[:provider.jwks_length]), keys)
}

@(private = "file")
publish :: proc(provider: ^Provider, ids: []string, keys: []^ecdsa.Private_Key) {
    jwk: [512]u8
    text: [2048]u8
    length: int
    length += copy(text[length:], "{\"keys\":[")
    for key, i in keys {
        if i > 0 { length += copy(text[length:], ",") }
        length += copy(text[length:], JwkOfEs256(key, ids[i], jwk[:]))
    }
    length += copy(text[length:], "]}")
    provider.jwks = {}
    provider.jwks_length = copy(provider.jwks[:], string(text[:length]))
}

@(private = "file")
tokenOf :: proc(key: ^ecdsa.Private_Key, id: string, out: []u8) -> string {
    return JwtSignEs256(key, id, fmt.tprintf("{{\"iss\":\"https://iss\",\"sub\":\"user-1\",\"aud\":\"client\",\"exp\":%d,\"iat\":1700000000}}", i64(1_800_000_000 + 600)), out)
}

@(test)
test_the_cache_fetches_once_and_follows_a_rotation_but_not_a_flood :: proc(t: ^testing.T) {
    old_key, new_key, stranger: ecdsa.Private_Key
    testing.expect(t, ecdsa.private_key_generate(&old_key, .SECP256R1))
    testing.expect(t, ecdsa.private_key_generate(&new_key, .SECP256R1))
    testing.expect(t, ecdsa.private_key_generate(&stranger, .SECP256R1))
    provider: ^Provider = new(Provider)
    defer free(provider)
    publish(provider, {"old"}, {&old_key})
    cache: ^KeyCache = new(KeyCache)
    defer free(cache)
    cache.fetch, cache.user = serve, provider
    cache.min_gap = 200 * time.Millisecond
    metadata: ^Metadata = new(Metadata)
    defer free(metadata)
    out: [1024]u8
    scratch: [512]u8
    options: VerifyOptions = {issuer = "https://iss", audience = "client", now = 1_800_000_000}

    // the first check fetches, the second uses what is held
    _, error := KeyCacheVerify(cache, metadata, tokenOf(&old_key, "old", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NONE)
    _, error = KeyCacheVerify(cache, metadata, tokenOf(&old_key, "old", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NONE)
    testing.expect_value(t, provider.asked, 1)

    // the provider rotates: a token of the new key does not fit, but the gap since the fetch is too short to ask again
    publish(provider, {"old", "new"}, {&old_key, &new_key})
    _, error = KeyCacheVerify(cache, metadata, tokenOf(&new_key, "new", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NO_KEY)
    testing.expect_value(t, provider.asked, 1)
    // after the gap the same token makes one fetch and is accepted; the old key still works
    time.sleep(250 * time.Millisecond)
    _, error = KeyCacheVerify(cache, metadata, tokenOf(&new_key, "new", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NONE)
    testing.expect_value(t, provider.asked, 2)
    _, error = KeyCacheVerify(cache, metadata, tokenOf(&old_key, "old", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NONE)

    // forged tokens (a key nobody published) ask the provider at most once per gap, and are refused
    time.sleep(250 * time.Millisecond)
    for i in 0 ..< 20 {
        _, error = KeyCacheVerify(cache, metadata, tokenOf(&stranger, "new", out[:]), options, scratch[:])
        testing.expect_value(t, error, VerifyError.SIGNATURE)
        // the first one made the fetch; the gap is long from here on, 20 signatures on a loaded machine take more than the short gap of the test
        if i == 0 { cache.min_gap = 60 * time.Second }
    }
    testing.expect_value(t, provider.asked, 3)
}

@(test)
test_a_provider_that_is_down_keeps_the_held_keys_and_an_empty_cache_has_no_key :: proc(t: ^testing.T) {
    key: ecdsa.Private_Key
    testing.expect(t, ecdsa.private_key_generate(&key, .SECP256R1))
    provider: ^Provider = new(Provider)
    defer free(provider)
    publish(provider, {"k"}, {&key})
    cache: ^KeyCache = new(KeyCache)
    defer free(cache)
    cache.fetch, cache.user = serve, provider
    cache.max_age = 100 * time.Millisecond
    metadata: ^Metadata = new(Metadata)
    defer free(metadata)
    out: [1024]u8
    scratch: [512]u8
    options: VerifyOptions = {issuer = "https://iss", audience = "client", now = 1_800_000_000}

    // nothing held and nothing to fetch: NO_KEY, not a crash
    provider.fail = true
    _, error := KeyCacheVerify(cache, metadata, tokenOf(&key, "k", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NO_KEY)
    // the provider comes up
    provider.fail = false
    _, error = KeyCacheVerify(cache, metadata, tokenOf(&key, "k", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NONE)
    // the keys are old and the provider is down again: the held keys still check
    time.sleep(150 * time.Millisecond)
    provider.fail = true
    asked: int = provider.asked
    _, error = KeyCacheVerify(cache, metadata, tokenOf(&key, "k", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NONE)
    testing.expect_value(t, provider.asked, asked + 1)
    // cleared: asked again
    KeyCacheClear(cache)
    provider.fail = false
    _, error = KeyCacheVerify(cache, metadata, tokenOf(&key, "k", out[:]), options, scratch[:])
    testing.expect_value(t, error, VerifyError.NONE)
}
