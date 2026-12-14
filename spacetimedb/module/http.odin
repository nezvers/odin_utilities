package spacetimedb_module

// HTTP requests from a procedure (a reducer and a view cannot make one, and no transaction may be open: ask first, then `TransactionBegin` to store what came):
//
//     buffer: [64 * 1024]u8                   // the response lives in it: too big for the stack, make it global
//     response, error := module.HttpSend({url = "https://example.com/scores", method = .POST, body = body,
//         headers = {{"content-type", "application/json"}}, timeout_ms = 5000}, buffer[:])
//     if error != "" { ... }                  // the request did not reach an answer; any status (404 too) is an answer
//     if response.status == 200 { use(response.body) }
//
// The server refuses private and loopback addresses, waits 30 s when `timeout_ms` is 0 and 180 s at most.

import "core:strings"
import "../bsatn"

// The order of the variants on the wire
HttpMethod :: enum u8 {
    GET,
    HEAD,
    POST,
    PUT,
    DELETE,
    CONNECT,
    OPTIONS,
    TRACE,
    PATCH,
}

HttpHeader :: struct {
    name, value: string,
}

HttpRequest :: struct {
    method: HttpMethod,
    url: string,
    headers: []HttpHeader,
    body: []u8,
    timeout_ms: u32,        // 0: the default of the server
}

HttpResponse :: struct {
    status: int,
    body: []u8,
    headers: []u8,          // as they came; read with HttpHeaderValue
}

@(private)
http_buffer: [8192]u8       // the request without its body

@(private)
ERRNO_HTTP :: 21

// Sends the request and waits for the whole answer. The response (its headers and body) and the error text point into `buffer`.
HttpSend :: proc(request: HttpRequest, buffer: []u8) -> (response: HttpResponse, error: string) {
    writer: bsatn.Writer = bsatn.WriterMake(http_buffer[:])
    bsatn.WriteTag(&writer, u8(request.method))
    bsatn.WriteLength(&writer, len(request.headers))
    for header in request.headers {
        bsatn.WriteString(&writer, header.name)
        bsatn.WriteString(&writer, header.value)
    }
    if request.timeout_ms > 0 {
        bsatn.WriteTag(&writer, 0)
        bsatn.WriteI64(&writer, i64(request.timeout_ms) * 1000)
    } else {
        bsatn.WriteTag(&writer, 1)
    }
    bsatn.WriteString(&writer, request.url)
    bsatn.WriteTag(&writer, 2)          // HTTP/1.1
    if bsatn.WriterFailed(&writer) { return {}, "the url and the headers are too long" }

    // the host wants a pointer even for no body
    body: [^]u8 = raw_data(request.body) if len(request.body) > 0 else raw_data(http_buffer[:])
    sources: [2]BytesSource
    encoded: []u8 = bsatn.WriterBytes(&writer)
    status: u16 = host_http_request(raw_data(encoded), u32(len(encoded)), body, u32(len(request.body)), &sources)
    if status != 0 && status != ERRNO_HTTP { return {}, "no request can be made here: only a procedure with no open transaction can" }

    head, head_ok := readSource(sources[0], buffer)
    if !head_ok { return {}, "the response does not fit the buffer" }
    reader: bsatn.Reader = bsatn.ReaderMake(head)
    if status == ERRNO_HTTP {
        error = bsatn.ReadString(&reader)
        return {}, error if error != "" else "the request failed"
    }
    header_count: int = bsatn.ReadLength(&reader, 8)
    for _ in 0 ..< header_count {
        _ = bsatn.ReadString(&reader)
        _ = bsatn.ReadBytes(&reader)
    }
    headers_end: int = reader.at
    _ = bsatn.ReadTag(&reader)          // the version
    response.status = int(bsatn.ReadU16(&reader))
    if bsatn.ReaderFailed(&reader) { return {}, "the response of the server cannot be read" }
    response.headers = head[:headers_end]
    content, content_ok := readSource(sources[1], buffer[len(head):])
    if !content_ok { return {}, "the response does not fit the buffer" }
    response.body = content
    return
}

// The value of the first header of this name (in any case); it points into the buffer of HttpSend
HttpHeaderValue :: proc(response: HttpResponse, name: string) -> (value: string, found: bool) {
    reader: bsatn.Reader = bsatn.ReaderMake(response.headers)
    count: int = bsatn.ReadLength(&reader, 8)
    for _ in 0 ..< count {
        header: string = bsatn.ReadString(&reader)
        content: []u8 = bsatn.ReadBytes(&reader)
        if bsatn.ReaderFailed(&reader) { break }
        if strings.equal_fold(header, name) { return string(content), true }
    }
    return "", false
}
