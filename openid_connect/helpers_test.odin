#+build windows, linux, darwin, freebsd, openbsd, netbsd
package oidc

import "core:strings"
import "core:testing"

// The small pieces that the login is built of, each on its own: addresses, percent encoding, forms, random text, PKCE, the JSON reader, the clock.

@(test)
test_the_length_of_base64url_text :: proc(t: ^testing.T) {
    expected := [?]struct { bytes, length: int }{{0, 0}, {1, 2}, {2, 3}, {3, 4}, {4, 6}, {32, 43}, {64, 86}}
    for item in expected {
        testing.expect_value(t, Base64UrlLength(item.bytes), item.length)
        source := make([]u8, item.bytes)
        defer delete(source)
        text := make([]u8, Base64UrlLength(item.bytes))
        defer delete(text)
        testing.expect_value(t, len(Base64UrlEncode(source, text)), item.length)
    }
    // too small a buffer: nothing is written, the result is empty
    tiny: [3]u8
    testing.expect_value(t, len(Base64UrlEncode({1, 2, 3, 4}, tiny[:])), 0)
}

@(test)
test_the_header_of_a_token :: proc(t: ^testing.T) {
    scratch: [256]u8
    encoded: [256]u8
    header_json: string = `{"alg":"RS256","kid":"key-1","typ":"JWT"}`
    token: string = strings.concatenate({Base64UrlEncode(transmute([]u8)header_json, encoded[:]), ".e30.sig"}, context.temp_allocator)
    header, ok := JwtHeaderRead(token, scratch[:])
    testing.expect(t, ok)
    testing.expect_value(t, header.algorithm, "RS256")
    testing.expect_value(t, header.key_id, "key-1")
    testing.expect_value(t, header.type, "JWT")

    // without `alg` it is not a usable header; a header that is not base64url is not either; a token with no dots has no header
    no_alg: string = `{"kid":"k"}`
    token = strings.concatenate({Base64UrlEncode(transmute([]u8)no_alg, encoded[:]), ".e30.sig"}, context.temp_allocator)
    _, ok = JwtHeaderRead(token, scratch[:])
    testing.expect(t, !ok)
    _, ok = JwtHeaderRead("!!!.e30.sig", scratch[:])
    testing.expect(t, !ok)
    _, ok = JwtHeaderRead("nodots", scratch[:])
    testing.expect(t, !ok)
    // a decoded header that does not fit the scratch is refused, not cut
    tiny: [4]u8
    _, ok = JwtHeaderRead(strings.concatenate({Base64UrlEncode(transmute([]u8)header_json, encoded[:]), ".e30.sig"}, context.temp_allocator), tiny[:])
    testing.expect(t, !ok)
}

@(test)
test_the_json_reader_for_numbers_and_lists :: proc(t: ^testing.T) {
    json: string = `{"exp": 1893456000, "neg": -5, "frac": 1700000000.75, "text": "12", "aud": ["a", "b c", "d"], "one": "solo", "nested": {"exp": 7}}`
    exp, has_exp := JsonInt(json, "exp")
    testing.expect(t, has_exp)
    testing.expect_value(t, exp, 1893456000)                // the top level one, not the one in `nested`
    neg, _ := JsonInt(json, "neg")
    testing.expect_value(t, neg, -5)
    frac, has_frac := JsonInt(json, "frac")
    testing.expect(t, has_frac)
    testing.expect_value(t, frac, 1700000000)               // read up to the point
    _, has_text := JsonInt(json, "text")
    testing.expect(t, !has_text, "a string is not a number")
    _, has_missing := JsonInt(json, "missing")
    testing.expect(t, !has_missing)

    testing.expect(t, JsonHasString(json, "aud", "a"))
    testing.expect(t, JsonHasString(json, "aud", "b c"))
    testing.expect(t, JsonHasString(json, "aud", "d"))
    testing.expect(t, !JsonHasString(json, "aud", "b"), "a part of an element is not an element")
    testing.expect(t, !JsonHasString(json, "aud", "x"))
    testing.expect(t, JsonHasString(json, "one", "solo"))
    testing.expect(t, !JsonHasString(json, "one", "sol"))
    testing.expect(t, !JsonHasString(json, "exp", "1893456000"), "a number is not a string")
    testing.expect(t, !JsonHasString(json, "missing", "a"))
    testing.expect(t, !JsonHasString("not json", "aud", "a"))
}
