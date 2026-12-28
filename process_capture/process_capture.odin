#+build !js
// Run a program and keep what it prints, without polling: a drop in replacement of `os.process_exec`.
// Why: `os.process_exec` reads its pipes in a loop without any sleep (Odin of 2026-12), so a child that is quiet for a while (a build, a download, a
// `gh run watch`) holds one core of the machine at 100 % until it ends. Here the output goes to two files and the caller blocks in `os.process_wait`.
// Limits: the output is read after the child ended, not while it runs; for output that must be shown live, start the process yourself with `os.process_start`.
package proc_capture

import "core:fmt"
import "core:os"
import "core:sync"
import "core:testing"
import "base:runtime"

@(private)
counter: int

// Same arguments and results as `os.process_exec` (`desc.stdout` and `desc.stderr` must be nil). The two slices are allocated with `allocator`.
Exec :: proc(desc: os.Process_Desc, allocator: Allocator) -> (state: os.Process_State, stdout: []byte, stderr: []byte, err: os.Error) {
    assert(desc.stdout == nil && desc.stderr == nil, "Exec captures stdout and stderr itself")
    temp: string = os.temp_dir(context.temp_allocator) or_else "."
    base: string = fmt.tprintf("%s/process_capture_%d_%d", temp, os.get_pid(), sync.atomic_add(&counter, 1))
    out_path: string = fmt.tprintf("%s.out", base)
    err_path: string = fmt.tprintf("%s.err", base)
    out_file: ^os.File = os.open(out_path, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File) or_return
    err_file, err_open := os.open(err_path, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
    defer {
        os.remove(out_path)
        os.remove(err_path)
    }
    if err_open != nil {
        os.close(out_file)
        err = err_open
        return
    }
    started: os.Process_Desc = desc
    started.stdout, started.stderr = out_file, err_file
    process, start_error := os.process_start(started)
    // the child has its own handles: ours are closed whatever happened, so that the files can be read and removed
    os.close(out_file)
    os.close(err_file)
    if start_error != nil {
        err = start_error
        return
    }
    state, err = os.process_wait(process)
    stdout, _ = os.read_entire_file(out_path, allocator)
    stderr, _ = os.read_entire_file(err_path, allocator)
    return
}

Allocator :: runtime.Allocator


@(test)
test_the_output_and_exit_code_of_a_program_are_kept :: proc(t: ^testing.T) {
    state, stdout, stderr, err := Exec({command = {"odin", "version"}}, context.allocator)
    defer delete(stdout)
    defer delete(stderr)
    testing.expect_value(t, err, nil)
    testing.expect_value(t, state.exit_code, 0)
    testing.expect(t, len(stdout) > 0, "odin version prints its version")
}

@(test)
test_a_failing_program_gives_its_exit_code_and_stderr :: proc(t: ^testing.T) {
    // `odin` with a command it does not know exits with 1 and says why on stderr or stdout
    state, stdout, stderr, err := Exec({command = {"odin", "no_such_command_here"}}, context.allocator)
    defer delete(stdout)
    defer delete(stderr)
    testing.expect_value(t, err, nil)
    testing.expect(t, state.exit_code != 0, "a failure is not hidden")
    testing.expect(t, len(stdout) + len(stderr) > 0, "the message is kept")
}

@(test)
test_a_program_that_does_not_exist_is_an_error :: proc(t: ^testing.T) {
    _, stdout, stderr, err := Exec({command = {"this_program_does_not_exist_9f3a"}}, context.allocator)
    defer delete(stdout)
    defer delete(stderr)
    testing.expect(t, err != nil)
}
