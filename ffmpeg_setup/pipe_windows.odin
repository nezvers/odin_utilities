#+build windows
package ffmpeg_setup

import "core:os"
import win "core:sys/windows"

@(private)
pipeNotInherited :: proc(end: ^os.File) {
    win.SetHandleInformation(win.HANDLE(os.fd(end)), win.HANDLE_FLAG_INHERIT, 0)
}
