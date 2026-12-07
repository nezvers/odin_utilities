#+build !js
package p2p

import "core:encoding/base64"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

@(test)
ProxyParseTest :: proc(t: ^testing.T) {
    host, port, userinfo, kind, ok := ProxyParse("http://alice:s3cret@proxy.corp.example:8080/")
    testing.expect(t, ok && kind == .HTTP)
    testing.expect_value(t, host, "proxy.corp.example")
    testing.expect_value(t, port, 8080)
    testing.expect_value(t, userinfo, "alice:s3cret")
    host, port, userinfo, kind, ok = ProxyParse("proxy.corp.example")
    testing.expect(t, ok)
    testing.expect_value(t, port, 3128)
    testing.expect_value(t, userinfo, "")
    host, port, userinfo, kind, ok = ProxyParse("socks5h://bob:pw@proxy")
    testing.expect(t, ok && kind == .SOCKS5)
    testing.expect_value(t, port, 1080)
    testing.expect_value(t, userinfo, "bob:pw")
    host, port, userinfo, kind, ok = ProxyParse("socks4a://proxy")
    testing.expect(t, ok && kind == .SOCKS4)
    testing.expect_value(t, port, 1080)
    host, port, userinfo, kind, ok = ProxyParse("https://alice:pw@proxy.corp.example/")
    testing.expect(t, ok && kind == .HTTPS)
    testing.expect_value(t, port, 443)
    _, _, _, _, ok = ProxyParse("ftp://proxy:21")
    testing.expect(t, !ok)
    testing.expect_value(t, ProxyUnescape("CORP%5Calice"), "CORP\\alice")
    testing.expect_value(t, ProxyUnescape("100%"), "100%")
    testing.expect_value(t, ProxyUnescape("p%2"), "p%2")
    _, _, _, _, ok = ProxyParse("http://proxy:notaport")
    testing.expect(t, !ok)
    _, _, _, _, ok = ProxyParse("http://:8080")
    testing.expect(t, !ok)

    testing.expect(t, ProxyBypass("localhost,.corp.example, 10.0.0.1", "localhost"))
    testing.expect(t, ProxyBypass("localhost,.corp.example, 10.0.0.1", "derp.corp.example"))
    testing.expect(t, ProxyBypass("localhost,.corp.example, 10.0.0.1", "10.0.0.1"))
    testing.expect(t, !ProxyBypass("localhost,.corp.example", "derp1.tailscale.com"))
    testing.expect(t, ProxyBypass("*", "anything.example"))
    testing.expect(t, !ProxyBypass("", "anything.example"))
}

ProxyTestServer :: struct {
    listener: net.TCP_Socket,
    request: [512]byte,
    request_length: int,
    answer: string,
    tunnel_text: string,
}

ProxyTestServe :: proc(data: rawptr) {
    server: ^ProxyTestServer = cast(^ProxyTestServer)data
    client, _, accept_error := net.accept_tcp(server.listener)
    if accept_error != nil {
        return
    }
    defer net.close(client)
    net.set_option(client, .Receive_Timeout, time.Second * 3)
    for server.request_length < len(server.request) && !strings.contains(string(server.request[:server.request_length]), "\r\n\r\n") {
        count, error := net.recv_tcp(client, server.request[server.request_length:])
        if error != nil || count == 0 {
            return
        }
        server.request_length += count
    }
    net.send_tcp(client, transmute([]byte)server.answer)
    if server.tunnel_text != "" {
        net.send_tcp(client, transmute([]byte)server.tunnel_text)
    }
    time.sleep(100 * time.Millisecond)
}

// A fake proxy on loopback: the CONNECT request is what a real one would get, the answer decides what the client sees.
ProxyTestRun :: proc(t: ^testing.T, answer: string, userinfo: string) -> (socket: net.TCP_Socket, request: string, error: string, ok: bool, server: ^ProxyTestServer) {
    server = new(ProxyTestServer)
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    server.listener = listener
    server.answer = answer
    server.tunnel_text = "tunnel works" if strings.has_prefix(answer, "HTTP/1.1 200") else ""
    endpoint, _ := net.bound_endpoint(listener)
    worker: ^thread.Thread = thread.create_and_start_with_data(server, ProxyTestServe)
    url: string = fmt.tprintf("http://%s%s:%d", userinfo, "127.0.0.1", endpoint.port)
    socket, error, ok = TcpDialVia(url, "derp.example.test", 443)
    thread.join(worker)
    thread.destroy(worker)
    net.close(listener)
    request = string(server.request[:server.request_length])
    return
}

@(test)
ProxyConnectTest :: proc(t: ^testing.T) {
    socket, request, error, ok, server := ProxyTestRun(t, "HTTP/1.1 200 Connection established\r\n\r\n", "alice:s3cret@")
    defer free(server)
    testing.expect(t, ok)
    testing.expect(t, strings.has_prefix(request, "CONNECT derp.example.test:443 HTTP/1.1\r\n"))
    testing.expect(t, strings.contains(request, "Proxy-Authorization: Basic YWxpY2U6czNjcmV0\r\n"))       // alice:s3cret
    if ok {
        // the bytes after the proxy's header belong to the tunnel and were not eaten
        text: [32]byte
        count, _ := net.recv_tcp(socket, text[:])
        testing.expect_value(t, string(text[:count]), "tunnel works")
        net.close(socket)
    }

    server2: ^ProxyTestServer
    _, _, error, ok, server2 = ProxyTestRun(t, "HTTP/1.1 407 Proxy Authentication Required\r\n\r\n", "")
    defer free(server2)
    testing.expect(t, !ok)
    testing.expect(t, strings.contains(error, "user name and password"))
    delete(error)
    server3: ^ProxyTestServer
    _, _, error, ok, server3 = ProxyTestRun(t, "HTTP/1.1 403 Forbidden\r\n\r\n", "")
    defer free(server3)
    testing.expect(t, !ok)
    testing.expect(t, strings.contains(error, "403"))
    delete(error)
}

SocksTestServer :: struct {
    listener: net.TCP_Socket,
    wants_login: bool,
    reply_code: u8,
    login: [64]byte,
    login_length: int,
    request: [300]byte,
    request_length: int,
}

// A SOCKS5 server on loopback for one connection: the greeting, the login when it wants one, the CONNECT request, then a fixed answer.
SocksTestServe :: proc(data: rawptr) {
    server: ^SocksTestServer = cast(^SocksTestServer)data
    client, _, accept_error := net.accept_tcp(server.listener)
    if accept_error != nil {
        return
    }
    defer net.close(client)
    net.set_option(client, .Receive_Timeout, time.Second * 3)
    head: [2]byte
    if !ProxyReadExact(client, head[:]) {
        return
    }
    methods: [255]byte
    ProxyReadExact(client, methods[:head[1]])
    if server.wants_login {
        net.send_tcp(client, []byte{5, 2})
        header: [2]byte
        ProxyReadExact(client, header[:1])
        ProxyReadExact(client, header[:1])             // the length of the user name
        user_length: int = int(header[0])
        ProxyReadExact(client, server.login[:user_length])
        ProxyReadExact(client, header[:1])             // the length of the password
        password_length: int = int(header[0])
        ProxyReadExact(client, server.login[user_length:user_length + password_length])
        server.login_length = user_length + password_length
        net.send_tcp(client, []byte{1, 0})
    } else {
        net.send_tcp(client, []byte{5, 0})
    }
    request: [4]byte
    if !ProxyReadExact(client, request[:]) {
        return
    }
    size: [1]byte
    ProxyReadExact(client, size[:])
    ProxyReadExact(client, server.request[:int(size[0]) + 2])
    server.request_length = int(size[0]) + 2
    net.send_tcp(client, []byte{5, server.reply_code, 0, 1, 127, 0, 0, 1, 0x1f, 0x90})
    if server.reply_code == 0 {
        net.send_tcp(client, transmute([]byte)string("tunnel works"))
    }
    time.sleep(100 * time.Millisecond)
}

SocksTestRun :: proc(t: ^testing.T, userinfo: string, wants_login: bool, reply_code: u8) -> (socket: net.TCP_Socket, error: string, ok: bool, server: ^SocksTestServer) {
    server = new(SocksTestServer)
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    server.listener = listener
    server.wants_login = wants_login
    server.reply_code = reply_code
    endpoint, _ := net.bound_endpoint(listener)
    worker: ^thread.Thread = thread.create_and_start_with_data(server, SocksTestServe)
    url: string = fmt.tprintf("socks5://%s127.0.0.1:%d", userinfo, endpoint.port)
    socket, error, ok = TcpDialVia(url, "derp.example.test", 443)
    thread.join(worker)
    thread.destroy(worker)
    net.close(listener)
    return
}

@(test)
ProxySocks5Test :: proc(t: ^testing.T) {
    // no login: the name and the port arrive as asked, and the bytes after the answer belong to the tunnel
    socket, error, ok, server := SocksTestRun(t, "", false, 0)
    defer free(server)
    testing.expect(t, ok, error)
    testing.expect_value(t, string(server.request[:server.request_length]), "derp.example.test\x01\xbb")      // 443 = 0x01bb
    if ok {
        text: [32]byte
        count, _ := net.recv_tcp(socket, text[:])
        testing.expect_value(t, string(text[:count]), "tunnel works")
        net.close(socket)
    }
    // with the login the proxy asks for
    server2: ^SocksTestServer
    socket, error, ok, server2 = SocksTestRun(t, "alice:s3cret@", true, 0)
    defer free(server2)
    testing.expect(t, ok, error)
    testing.expect_value(t, string(server2.login[:server2.login_length]), "alices3cret")
    if ok {
        net.close(socket)
    }
    // a login wanted and none given, and a refusal
    server3: ^SocksTestServer
    _, error, ok, server3 = SocksTestRun(t, "", true, 0)
    defer free(server3)
    testing.expect(t, !ok && strings.contains(error, "user name and password"))
    delete(error)
    server4: ^SocksTestServer
    _, error, ok, server4 = SocksTestRun(t, "", false, 5)
    defer free(server4)
    testing.expect(t, !ok && strings.contains(error, "refused by the destination"))
    delete(error)
}

SocksTest4Server :: struct {
    listener: net.TCP_Socket,
    request: [300]byte,
    length: int,
    code: u8,
}

SocksTest4Serve :: proc(data: rawptr) {
    server: ^SocksTest4Server = cast(^SocksTest4Server)data
    client, _, accept_error := net.accept_tcp(server.listener)
    if accept_error != nil {
        return
    }
    defer net.close(client)
    net.set_option(client, .Receive_Timeout, time.Second * 3)
    // the request ends at the second zero byte of a SOCKS4a request (address 0.0.0.x), at the first of a plain one
    for server.length < len(server.request) {
        count, error := net.recv_tcp(client, server.request[server.length:])
        if error != nil || count <= 0 {
            return
        }
        server.length += count
        zeros: int
        if server.length > 8 {
            for b in server.request[8:server.length] {
                if b == 0 {
                    zeros += 1
                }
            }
            if zeros >= (2 if server.request[4] == 0 else 1) {
                break
            }
        }
    }
    net.send_tcp(client, []byte{0, server.code, 0, 0, 0, 0, 0, 0})
    if server.code == 90 {
        net.send_tcp(client, transmute([]byte)string("tunnel works"))
    }
    time.sleep(100 * time.Millisecond)
}

SocksTest4Run :: proc(t: ^testing.T, code: u8, user: string, host: string) -> (socket: net.TCP_Socket, error: string, ok: bool, server: ^SocksTest4Server) {
    server = new(SocksTest4Server)
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    server.listener = listener
    server.code = code
    endpoint, _ := net.bound_endpoint(listener)
    worker: ^thread.Thread = thread.create_and_start_with_data(server, SocksTest4Serve)
    socket, error, ok = TcpDialVia(fmt.tprintf("socks4a://%s127.0.0.1:%d", user, endpoint.port), host, 443)
    thread.join(worker)
    thread.destroy(worker)
    net.close(listener)
    return
}

@(test)
ProxySocks4Test :: proc(t: ^testing.T) {
    // a name: SOCKS4a (address 0.0.0.1, the name after the ident name)
    socket, error, ok, server := SocksTest4Run(t, 90, "ident:ignored@", "derp.example.test")
    defer free(server)
    testing.expect(t, ok, error)
    testing.expect_value(t, string(server.request[:server.length]), "\x04\x01\x01\xbb\x00\x00\x00\x01ident\x00derp.example.test\x00")
    if ok {
        text: [32]byte
        count, _ := net.recv_tcp(socket, text[:])
        testing.expect_value(t, string(text[:count]), "tunnel works")
        net.close(socket)
    }
    // an address goes as itself, and a refusal is said in words
    server2: ^SocksTest4Server
    _, error, ok, server2 = SocksTest4Run(t, 91, "", "192.0.2.7")
    defer free(server2)
    testing.expect(t, !ok && strings.contains(error, "SOCKS code 91"))
    delete(error)
    testing.expect_value(t, string(server2.request[:server2.length]), "\x04\x01\x01\xbb\xc0\x00\x02\x07\x00")
}

// A proxy that wants a login of the NTLM kind (our own NTLMv2 against the example user) or of the Windows kind (SSPI against this
// computer's accounts), on one connection, with a body on every 407 that has to be read and thrown away.
LoginTestServer :: struct {
    listener: net.TCP_Socket,
    sspi: bool,
    authenticated: bool,
    requests: int,
}

LOGIN_TEST_CHALLENGE :: [8]byte{0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef}
LOGIN_TEST_TIME :: u64(0x01d9_0000_0000_0011)

// The answer of the proxy to one request, and whether the login is complete.
LoginTestAnswer :: proc(server: ^LoginTestServer, authorization: string, sspi_server: rawptr) -> (reply: string) {
    if authorization == "" {
        return "HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Negotiate\r\nProxy-Authenticate: NTLM\r\nContent-Length: 5\r\n\r\nhello"
    }
    space: int = strings.index_byte(authorization, ' ')
    token_bytes, _ := base64.decode(authorization[space + 1:], allocator = context.temp_allocator)
    reply = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n"
    if server.sspi {
        when ODIN_OS == .Windows {
            output, done, step_ok := SspiServerStep(cast(^SspiServer)sspi_server, token_bytes)
            defer delete(output)
            if step_ok && done {
                server.authenticated = true
                reply = "HTTP/1.1 200 Connection established\r\n\r\n"
            } else if step_ok {
                reply = fmt.tprintf("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: Negotiate %s\r\nContent-Length: 0\r\n\r\n", ProxyBase64(output))
            }
        }
    } else if len(token_bytes) > 8 && token_bytes[8] == 1 {
        // the CHALLENGE of the example, with a timestamp in its target information
        info: [12]byte
        info[0], info[2] = 7, 8
        for i in 0 ..< 8 {
            info[4 + i] = u8(LOGIN_TEST_TIME >> (8 * uint(i)))
        }
        challenge: [48 + len(info)]byte
        copy(challenge[:], NTLM_SIGNATURE)
        challenge[8] = 2
        challenge[20], challenge[21], challenge[22], challenge[23] = 0x05, 0x82, 0x88, 0xA0
        fixed: [8]byte = LOGIN_TEST_CHALLENGE
        copy(challenge[24:], fixed[:])
        challenge[40], challenge[44] = u8(len(info)), 48
        copy(challenge[48:], info[:])
        reply = fmt.tprintf("HTTP/1.1 407 Proxy Authentication Required\r\nProxy-Authenticate: NTLM %s\r\nContent-Length: 0\r\n\r\n", ProxyBase64(challenge[:]))
    } else if len(token_bytes) > 64 && token_bytes[8] == 3 {
        // the response is checked as the server would: the same proof from the password it knows
        size: int = int(token_bytes[20]) | int(token_bytes[21]) << 8
        offset: int = int(token_bytes[24]) | int(token_bytes[25]) << 8
        response: []byte = token_bytes[offset:offset + size]
        blob: []byte = response[16:]
        file_time: u64
        for i in 0 ..< 8 {
            file_time |= u64(blob[8 + i]) << (8 * uint(i))
        }
        client_challenge: [8]byte
        copy(client_challenge[:], blob[16:24])
        key: [16]byte = NtlmHashV2("alice", "CORP", "s3cret")
        expected: []byte = NtlmResponseV2(key, LOGIN_TEST_CHALLENGE, client_challenge, file_time, blob[28:len(blob) - 4], context.temp_allocator)
        if string(expected) == string(response) && file_time == LOGIN_TEST_TIME {
            server.authenticated = true
            reply = "HTTP/1.1 200 Connection established\r\n\r\n"
        }
    }
    return
}

LoginTestServe :: proc(data: rawptr) {
    server: ^LoginTestServer = cast(^LoginTestServer)data
    client, _, accept_error := net.accept_tcp(server.listener)
    if accept_error != nil {
        return
    }
    defer net.close(client)
    net.set_option(client, .Receive_Timeout, time.Second * 5)
    io: ProxyIo = {socket = client}
    sspi_pointer: rawptr
    when ODIN_OS == .Windows {
        sspi_server: SspiServer
        sspi_ready: bool = server.sspi && SspiServerOpen(&sspi_server)
        sspi_pointer = &sspi_server
        defer if sspi_ready {
            SspiServerClose(&sspi_server)
        }
    }
    request: [4096]byte
    for _ in 0 ..< 6 {
        length: int
        for !strings.contains(string(request[:length]), "\r\n\r\n") {
            count: int = ProxyIoRecv(&io, request[length:])
            if count < 0 {
                return
            }
            length += count
        }
        server.requests += 1
        values: [1]string
        authorization: string
        if ProxyHeaders(string(request[:length]), "proxy-authorization", values[:]) == 1 {
            authorization = values[0]
        }
        reply: string = LoginTestAnswer(server, authorization, sspi_pointer)
        ProxyIoSend(&io, transmute([]byte)reply)
        if server.authenticated {
            time.sleep(50 * time.Millisecond)
            return
        }
    }
}

LoginTestRun :: proc(t: ^testing.T, userinfo: string, sspi: bool) -> (error: string, ok: bool, server: ^LoginTestServer) {
    server = new(LoginTestServer)
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    server.listener = listener
    server.sspi = sspi
    endpoint, _ := net.bound_endpoint(listener)
    worker: ^thread.Thread = thread.create_and_start_with_data(server, LoginTestServe)
    socket: net.TCP_Socket
    socket, error, ok = TcpDialVia(fmt.tprintf("http://%s127.0.0.1:%d", userinfo, endpoint.port), "derp.example.test", 443)
    if ok {
        net.close(socket)
    }
    thread.join(worker)
    thread.destroy(worker)
    net.close(listener)
    return
}

@(test)
ProxyNtlmLoginTest :: proc(t: ^testing.T) {
    // a domain user: no Basic first, NEGOTIATE, the CHALLENGE (with a timestamp), AUTHENTICATE that the server verifies
    error, ok, server := LoginTestRun(t, "CORP%5Calice:s3cret@", false)
    defer free(server)
    testing.expect(t, ok, error)
    testing.expect(t, server.authenticated)
    testing.expect_value(t, server.requests, 3)
    // a wrong password is refused in words
    server2: ^LoginTestServer
    error, ok, server2 = LoginTestRun(t, "CORP%5Calice:wrong@", false)
    defer free(server2)
    testing.expect(t, !ok && strings.contains(error, "refused"))
    delete(error)
    // no credentials, and (outside Windows) no SSPI to ask: the message says what to give
    when ODIN_OS != .Windows {
        server3: ^LoginTestServer
        error, ok, server3 = LoginTestRun(t, "", false)
        defer free(server3)
        testing.expect(t, !ok && strings.contains(error, "DOMAIN"))
        delete(error)
    }
}

// The login of the Windows user through SSPI, with the proxy checking it against the accounts of this computer.
@(test)
ProxySspiLoginTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        error, ok, server := LoginTestRun(t, "", true)
        defer free(server)
        testing.expect(t, ok, error)
        testing.expect(t, server.authenticated)
    }
}

// An https:// proxy that is not speaking TLS: the failure says so and nothing hangs or leaks.
@(test)
ProxyHttpsFailureTest :: proc(t: ^testing.T) {
    server := new(ProxyTestServer)
    defer free(server)
    listener, listen_error := net.listen_tcp({address = net.IP4_Loopback, port = 0})
    testing.expect(t, listen_error == nil)
    server.listener = listener
    server.answer = "HTTP/1.1 400 Bad Request\r\n\r\nthis is not TLS"
    endpoint, _ := net.bound_endpoint(listener)
    worker: ^thread.Thread = thread.create_and_start_with_data(server, ProxyTestServe)
    _, error, ok := TcpDialVia(fmt.tprintf("https://127.0.0.1:%d", endpoint.port), "derp.example.test", 443)
    thread.join(worker)
    thread.destroy(worker)
    net.close(listener)
    testing.expect(t, !ok && strings.contains(error, "TLS connection to the proxy"))
    delete(error)
}
