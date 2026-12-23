#+build windows
package browser_drive

import "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
    CreateJobObjectW :: proc(attributes: rawptr, name: windows.LPCWSTR) -> windows.HANDLE ---
    SetInformationJobObject :: proc(job: windows.HANDLE, info_class: i32, info: rawptr, length: u32) -> windows.BOOL ---
    AssignProcessToJobObject :: proc(job: windows.HANDLE, process: windows.HANDLE) -> windows.BOOL ---
    TerminateJobObject :: proc(job: windows.HANDLE, exit_code: u32) -> windows.BOOL ---
}

// A browser is several processes (the main one, the renderers, the GPU process). Killing the main one leaves the others running, and a test
// program that is itself killed (a timeout, a stopped task) never reaches DriverStop: the browsers stayed as idle processes and took CPU time from
// whatever was measured next. A job object with "kill on close" owns the whole tree: the system ends it when the job handle closes, which
// also happens when this program dies.
JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS :: 9
JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE :: 0x2000

driverJobMake :: proc(process_handle: uintptr) -> uintptr {
    job: windows.HANDLE = CreateJobObjectW(nil, nil)
    if job == nil { return 0 }
    // JOBOBJECT_EXTENDED_LIMIT_INFORMATION is 144 bytes on 64 bit Windows, LimitFlags is the u32 at offset 16 (after two 64 bit time limits)
    info: [144]u8
    (cast(^u32)&info[16])^ = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    if !SetInformationJobObject(job, JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS, &info[0], len(info)) ||
       !AssignProcessToJobObject(job, windows.HANDLE(process_handle)) {
        windows.CloseHandle(job)
        return 0
    }
    return uintptr(job)
}

// Ends every process of the job and closes it
driverJobEnd :: proc(job: uintptr) {
    if job == 0 { return }
    TerminateJobObject(windows.HANDLE(job), 1)
    windows.CloseHandle(windows.HANDLE(job))
}
