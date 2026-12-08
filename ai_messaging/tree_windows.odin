#+build windows
// A command and everything it starts, as one thing that can be stopped (remote.odin). Killing the shell alone leaves what it started
// running. A job object holds them all, and ends them when its last handle closes: also when this program is force killed.
package ai_messaging

import "core:os"
import "core:time"
import win32 "core:sys/windows"

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
    CreateJobObjectW :: proc(attributes: rawptr, name: [^]u16) -> win32.HANDLE ---
    SetInformationJobObject :: proc(job: win32.HANDLE, class: i32, information: rawptr, length: u32) -> win32.BOOL ---
    AssignProcessToJobObject :: proc(job: win32.HANDLE, process: win32.HANDLE) -> win32.BOOL ---
    TerminateJobObject :: proc(job: win32.HANDLE, exit_code: u32) -> win32.BOOL ---
}

@(private = "file")
JOB_EXTENDED_LIMITS :: 9
@(private = "file")
JOB_KILL_ON_CLOSE :: 0x2000

// JOBOBJECT_EXTENDED_LIMIT_INFORMATION
@(private = "file")
JobLimits :: struct {
    process_time, job_time: i64,
    flags: u32,
    working_set_min, working_set_max: uint,
    active_processes: u32,
    affinity: uint,
    priority, scheduling: u32,
    io: [6]u64,
    process_memory, job_memory, peak_process_memory, peak_job_memory: uint,
}

ShellTree :: struct {
    process: os.Process,
    job: win32.HANDLE,                   // nil: Windows refused one, only the shell can be stopped
}

@(private = "file")
JobSetFlags :: proc(job: win32.HANDLE, flags: u32) -> bool {
    limits: JobLimits = {flags = flags}
    return bool(SetInformationJobObject(job, JOB_EXTENDED_LIMITS, &limits, size_of(limits)))
}

// `out` gets both outputs and must be inheritable. The caller holds agent_spawn_mutex.
ShellTreeStart :: proc(tree: ^ShellTree, arguments: []string, environment: []string, working_dir: string, out: ^os.File) -> os.Error {
    process := os.process_start({working_dir = working_dir, env = environment, command = arguments, stdout = out, stderr = out}) or_return
    tree^ = {process = process}
    // (what the shell starts before this line would be missed: it is still loading)
    job: win32.HANDLE = CreateJobObjectW(nil, nil)       // not inheritable: only our death may close the last handle
    if job != nil && (!JobSetFlags(job, JOB_KILL_ON_CLOSE) || !AssignProcessToJobObject(job, win32.HANDLE(process.handle))) {
        win32.CloseHandle(job)
        job = nil
    }
    tree.job = job
    return nil
}

// Has the shell ended by itself? What it left running is then left alone.
ShellTreeEnded :: proc(tree: ^ShellTree) -> (ended: bool, exit_code: i32) {
    state, wait_error := os.process_wait(tree.process, 0)
    if wait_error != nil || !state.exited {
        return
    }
    if tree.job != nil {
        JobSetFlags(tree.job, 0)
        win32.CloseHandle(tree.job)
        tree.job = nil
    }
    return true, i32(state.exit_code)
}

// What the death of this program does to a running command, for the test: the system closes our handles.
ShellTreeAbandon :: proc(tree: ^ShellTree) {
    win32.CloseHandle(tree.job)
    tree.job = nil
}

// Stops the shell and everything it started.
ShellTreeKill :: proc(tree: ^ShellTree) {
    if tree.job != nil {
        TerminateJobObject(tree.job, 1)
        win32.CloseHandle(tree.job)
        tree.job = nil
    } else {
        _ = os.process_kill(tree.process)
    }
    _, _ = os.process_wait(tree.process, 3000 * time.Millisecond)
}
