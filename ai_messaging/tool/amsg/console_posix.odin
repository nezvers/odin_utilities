#+build !windows
package main

import "core:os"

// A terminal here reads UTF-8 already.
ConsoleUtf8 :: proc() {
}

// What stdin sent (a pipe, or a terminal when the screen is not used): waits for at least one byte.
ConsoleRead :: proc(buffer: []byte) -> (length: int, ok: bool) {
    count, error := os.read(os.stdin, buffer)
    return count, error == nil && count > 0
}
