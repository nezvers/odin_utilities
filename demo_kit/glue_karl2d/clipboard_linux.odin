package demo_kit_karl2d

// The clipboard of Linux for the Karl2D backend (Karl2D has none). The clipboard of X11 and Wayland is a conversation that the owner
// has to keep up for as long as the text is on offer, so this asks the usual tools to do it: wl-copy / wl-paste (package wl-clipboard)
// under Wayland, else xclip or xsel. Without any of them the kit's own copy inside of the program is what is left.

import "core:os"
import "core:testing"
import "core:time"
import kit ".."

CLIPBOARD_WAIT :: 500 * time.Millisecond       // a program that owns the clipboard and does not answer must not stop the game

systemClipboardGet :: proc(buffer: []u8) -> int {
    if os.get_env("WAYLAND_DISPLAY", context.temp_allocator) != "" {
        if count, ran := clipboardRead({"wl-paste", "--no-newline", "--type", "text"}, buffer); ran {
            return count
        }
    }
    if count, ran := clipboardRead({"xclip", "-selection", "clipboard", "-o"}, buffer); ran {
        return count
    }
    count, _ := clipboardRead({"xsel", "--clipboard", "--output"}, buffer)
    return count
}

systemClipboardSet :: proc(text: string) {
    if os.get_env("WAYLAND_DISPLAY", context.temp_allocator) != "" && clipboardWrite({"wl-copy"}, text) {
        return
    }
    if !clipboardWrite({"xclip", "-selection", "clipboard", "-i"}, text) {
        clipboardWrite({"xsel", "--clipboard", "--input"}, text)
    }
}

// What `command` prints, into `buffer`. `ran` false: there is no such program. A command that fails (an empty clipboard) or takes too
// long gives 0 bytes.
clipboardRead :: proc(command: []string, buffer: []u8) -> (count: int, ran: bool) {
    reader, writer, pipe_error := os.pipe()
    if pipe_error != nil { return }
    defer os.close(reader)
    process, start_error := os.process_start({command = command, stdout = writer})
    os.close(writer)                            // ours: else the end of the text never shows
    if start_error != nil { return }
    ran = true
    started: time.Tick = time.tick_now()
    complete: bool
    for count < len(buffer) {
        has_data, data_error := os.pipe_has_data(reader)
        if has_data {
            read, read_error := os.read(reader, buffer[count:])
            count += max(read, 0)
            if read <= 0 || read_error != nil {
                complete = true
                break
            }
        } else if data_error != nil {
            complete = true                     // the other end is closed
            break
        } else if time.tick_since(started) >= CLIPBOARD_WAIT {
            break
        } else {
            time.sleep(time.Millisecond)
        }
    }
    complete ||= count == len(buffer)
    state, wait_error := os.process_wait(process, 100 * time.Millisecond)
    if wait_error != nil || !state.exited {
        _ = os.process_kill(process)
        state, _ = os.process_wait(process, 100 * time.Millisecond)
        complete = false
    }
    _ = os.process_close(process)
    if !complete || state.exit_code != 0 { count = 0 }
    return
}

// Gives `text` to `command` on its input. False: there is no such program, or it failed.
clipboardWrite :: proc(command: []string, text: string) -> bool {
    reader, writer, pipe_error := os.pipe()
    if pipe_error != nil { return false }
    defer os.close(reader)
    // written before the program starts (it fits into the pipe): a program that ends early cannot break our write
    _, write_error := os.write_string(writer, text[:min(len(text), kit.CLIPBOARD_LOCAL)])
    os.close(writer)
    if write_error != nil { return false }
    // no pipes for what it prints: wl-copy and xclip stay behind to serve the text, and would keep them open
    process, start_error := os.process_start({command = command, stdin = reader})
    if start_error != nil { return false }
    state, wait_error := os.process_wait(process, CLIPBOARD_WAIT)
    if wait_error != nil || !state.exited {
        _ = os.process_kill(process)
        _, _ = os.process_wait(process, 100 * time.Millisecond)
    }
    _ = os.process_close(process)
    return wait_error == nil && state.exited && state.exit_code == 0
}

// Stand in commands: the real clipboard of whoever runs the tests is not touched.
@(test)
ClipboardCommandsTest :: proc(t: ^testing.T) {
    buffer: [64]u8
    count, ran := clipboardRead({"printf", "a code#123"}, buffer[:])
    testing.expect(t, ran)
    testing.expect_value(t, string(buffer[:count]), "a code#123")

    count, ran = clipboardRead({"false"}, buffer[:])
    testing.expect(t, ran && count == 0)
    _, ran = clipboardRead({"no-such-program-here"}, buffer[:])
    testing.expect(t, !ran)

    started: time.Tick = time.tick_now()
    count, ran = clipboardRead({"sleep", "5"}, buffer[:])
    testing.expect(t, ran && count == 0)
    testing.expect(t, time.tick_since(started) < 2 * time.Second)

    testing.expect(t, clipboardWrite({"grep", "-qx", "to the clipboard"}, "to the clipboard"))
    testing.expect(t, !clipboardWrite({"grep", "-qx", "something else"}, "to the clipboard"))
    testing.expect(t, !clipboardWrite({"no-such-program-here"}, "x"))
}
