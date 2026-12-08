package main

import "core:sys/windows"

// The console reads what is printed as UTF-8 (the question box, other languages in answers), not as the system's old code page.
ConsoleUtf8 :: proc() {
    windows.SetConsoleOutputCP(.UTF8)
}
