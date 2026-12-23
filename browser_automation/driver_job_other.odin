#+build !windows
package browser_drive

// Linux and macOS: no job object; DriverStop kills the main process (a browser there quits its children with it)
driverJobMake :: proc(process_handle: uintptr) -> uintptr {
    return 0
}

driverJobEnd :: proc(job: uintptr) {}
