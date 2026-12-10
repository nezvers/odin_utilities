package mux

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

// The times of formats: tmux runs the status line through `strftime` before its `#{}` are replaced, and `#{t:...}` writes a time. Our own `strftime`: the one
// of Windows ends the program on a letter it does not know, and a configuration is written by hand.

DAY_NAMES := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
MONTH_NAMES := [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}

// A moment as the clock of this computer says it. `at` is in seconds since 1970. (Only the server's one thread asks.)
LocalTime :: proc(at: i64) -> libc.tm {
    t: libc.time_t = libc.time_t(at)
    parts: ^libc.tm = libc.localtime(&t)
    return parts^ if parts != nil else {}
}

Now :: proc() -> i64 {
    return i64(libc.time(nil))
}

// `format` with the `%` of `strftime` replaced (the names are English); `-` after the `%` leaves out the padding, a letter that is not known stays as written.
TimeText :: proc(format: string, parts: libc.tm) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for i := 0; i < len(format); i += 1 {
        if format[i] != '%' || i + 1 >= len(format) {
            strings.write_byte(&out, format[i])
            continue
        }
        start: int = i
        i += 1
        plain: bool = format[i] == '-'
        if plain && i + 1 < len(format) {
            i += 1
        }
        if !TimeField(&out, format[i], parts, plain) {
            strings.write_string(&out, format[start:i + 1])
        }
    }
    return strings.to_string(out)
}

@(private = "file")
TimeField :: proc(out: ^strings.Builder, letter: u8, parts: libc.tm, plain: bool) -> bool {
    number :: proc(out: ^strings.Builder, value: int, width: int, plain: bool, space: bool = false) {
        switch {
        case plain:
            fmt.sbprintf(out, "%d", value)
        case space:
            fmt.sbprintf(out, "% *d", width, value)
        case:
            fmt.sbprintf(out, "%0*d", width, value)
        }
    }
    year: int = int(parts.tm_year) + 1900
    month: int = clamp(int(parts.tm_mon), 0, 11)
    weekday: int = clamp(int(parts.tm_wday), 0, 6)
    day, hour, minute, second: int = int(parts.tm_mday), int(parts.tm_hour), int(parts.tm_min), int(parts.tm_sec)
    twelve: int = (hour + 11) % 12 + 1
    switch letter {
    case 'a':
        strings.write_string(out, DAY_NAMES[weekday][:3])
    case 'A':
        strings.write_string(out, DAY_NAMES[weekday])
    case 'b', 'h':
        strings.write_string(out, MONTH_NAMES[month][:3])
    case 'B':
        strings.write_string(out, MONTH_NAMES[month])
    case 'c':
        strings.write_string(out, TimeText("%a %b %e %H:%M:%S %Y", parts))
    case 'C':
        number(out, year / 100, 2, plain)
    case 'd':
        number(out, day, 2, plain)
    case 'D', 'x':
        strings.write_string(out, TimeText("%m/%d/%y", parts))
    case 'e':
        number(out, day, 2, plain, true)
    case 'F':
        strings.write_string(out, TimeText("%Y-%m-%d", parts))
    case 'H':
        number(out, hour, 2, plain)
    case 'I':
        number(out, twelve, 2, plain)
    case 'j':
        number(out, int(parts.tm_yday) + 1, 3, plain)
    case 'k':
        number(out, hour, 2, plain, true)
    case 'l':
        number(out, twelve, 2, plain, true)
    case 'm':
        number(out, month + 1, 2, plain)
    case 'M':
        number(out, minute, 2, plain)
    case 'n':
        strings.write_byte(out, '\n')
    case 'p':
        strings.write_string(out, "AM" if hour < 12 else "PM")
    case 'P':
        strings.write_string(out, "am" if hour < 12 else "pm")
    case 'r':
        strings.write_string(out, TimeText("%I:%M:%S %p", parts))
    case 'R':
        strings.write_string(out, TimeText("%H:%M", parts))
    case 's':
        t: libc.tm = parts
        fmt.sbprintf(out, "%d", i64(libc.mktime(&t)))
    case 'S':
        number(out, second, 2, plain)
    case 't':
        strings.write_byte(out, '\t')
    case 'T', 'X':
        strings.write_string(out, TimeText("%H:%M:%S", parts))
    case 'u':
        number(out, weekday if weekday > 0 else 7, 1, plain)
    case 'w':
        number(out, weekday, 1, plain)
    case 'y':
        number(out, year % 100, 2, plain)
    case 'Y':
        number(out, year, 4, plain)
    case '%':
        strings.write_byte(out, '%')
    case:
        return false
    }
    return true
}

// `#{t/p:...}`: the time of day for the last 24 hours, else the date, shorter the older it is.
PrettyTime :: proc(at: i64, now: i64) -> string {
    age: i64 = max(now - at, 0)
    then, current: libc.tm = LocalTime(at), LocalTime(now)
    format: string
    switch {
    case age < 24 * 3600:
        format = "%H:%M"
    case (then.tm_year == current.tm_year && then.tm_mon == current.tm_mon) || age < 28 * 24 * 3600:
        format = "%a%d"
    case (then.tm_year == current.tm_year && then.tm_mon < current.tm_mon) || (then.tm_year == current.tm_year - 1 && then.tm_mon > current.tm_mon):
        format = "%d%b"
    case:
        format = "%h%y"
    }
    return TimeText(format, then)
}

// The name of this computer (what a pane is titled until its program says otherwise).
HostName :: proc() -> string {
    name: string = os.get_env("COMPUTERNAME" if ODIN_OS == .Windows else "HOSTNAME", context.temp_allocator)
    if name == "" {
        if data, error := os.read_entire_file("/etc/hostname", context.temp_allocator); error == nil {
            name = strings.trim_space(string(data))
        }
    }
    return name if name != "" else "localhost"
}

@(test)
TimeTest :: proc(t: ^testing.T) {
    parts: libc.tm = {tm_year = 126, tm_mon = 0, tm_mday = 5, tm_hour = 14, tm_min = 7, tm_sec = 9, tm_wday = 1, tm_yday = 4}
    testing.expect_value(t, TimeText("%H:%M %d-%b-%y", parts), "14:07 05-Jan-26")
    testing.expect_value(t, TimeText("%a %A %B|%e|%-d %l %I%p %j %F %T 100%% %Q %", parts), "Mon Monday January| 5|5  2 02PM 005 2026-01-05 14:07:09 100% %Q %")
    now: i64 = Now()
    testing.expect_value(t, PrettyTime(now - 60, now), TimeText("%H:%M", LocalTime(now - 60)))
    testing.expect_value(t, len(PrettyTime(now - 400 * 24 * 3600, now)), 5)        // "Nov25"
}
