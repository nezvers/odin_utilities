package main

import "core:sys/windows"

// The console reads what is printed as UTF-8 (the question box, other languages in answers), not as the system's old code page.
ConsoleUtf8 :: proc() {
    windows.SetConsoleOutputCP(.UTF8)
}

// The Windows console has no 4095 limit (the read size decides), so its own line editing stays.
ConsoleKeys :: proc() -> bool {
    return false
}

ConsoleRestore :: proc() {
}
