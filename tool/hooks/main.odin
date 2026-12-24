// The git hook of odin_utilities, written in Odin like the other tools: a push runs the tests and the browser checks of the packages the pushed commits changed (tool/test --since <what the
// remote has> --committed --browser --direct: the packages that import a changed one are left to the full run before a commit) and is stopped when one fails.
// --committed: only what the pushed commits change; uncommitted work in the checkout (someone else's, a tool it is running) is not part of a push.
//
//     odin run tool/hooks -- install      writes .git/hooks/pre-push (a one line script that calls this tool); run it from odin_utilities
//     odin run tool/hooks -- uninstall    removes it
//     odin run tool/hooks -- pre-push     what the hook runs (git passes the refs on stdin); `git push --no-verify` skips it
package hooks

import "core:fmt"
import "core:os"
import "core:strings"

HOOK_PATH :: ".git/hooks/pre-push"
// The program of this tool is built under a name of its own (the shell's process id), so two pushes at once do not build over each other's; a
// relative path, since Git Bash would rewrite an absolute one before Odin on Windows sees it.
HOOK_SCRIPT :: "#!/bin/sh\n# written by `odin run tool/hooks -- install`\nprogram=\".git/hooks/pre-push-$$.exe\"\nodin run tool/hooks -out:\"$program\" -- pre-push \"$@\"\nstatus=$?\nrm -f \"$program\"\nexit $status\n"
ZERO_SHA :: "0000000000000000000000000000000000000000"

main :: proc() {
	if len(os.args) < 2 { usage() }
	switch os.args[1] {
	case "install":
		if os.write_entire_file(HOOK_PATH, HOOK_SCRIPT) != nil {
			fmt.eprintln("could not write", HOOK_PATH, "(run it from the root of odin_utilities)")
			os.exit(1)
		}
		fmt.println("installed", HOOK_PATH)
	case "uninstall":
		if os.exists(HOOK_PATH) { os.remove(HOOK_PATH) }
		fmt.println("removed", HOOK_PATH)
	case "pre-push": os.exit(prePush())
	case: usage()
	}
}

usage :: proc() {
	fmt.eprintln("usage: odin run tool/hooks -- install | uninstall | pre-push")
	os.exit(2)
}

// Exit code 0 lets the push go on. A commit that the remote already has is the base of what changed; a new branch is compared with main.
prePush :: proc() -> int {
	input, read_error := os.read_entire_file(os.stdin, context.allocator)
	if read_error != nil { return 0 }
	base: string
	for line in strings.split_lines(string(input), context.temp_allocator) {
		fields: []string = strings.fields(line, context.temp_allocator)
		// <local ref> <local sha> <remote ref> <remote sha>
		if len(fields) != 4 || fields[1] == ZERO_SHA { continue } // a deleted branch has nothing to test
		candidate: string = fields[3]
		if candidate == ZERO_SHA || !commitExists(candidate) { candidate = "main" }
		base = candidate
	}
	if base == "" { return 0 }
	fmt.printfln("pre-push: tests and browser checks of the packages the commits since %s change (not uncommitted work, not dependents) (git push --no-verify skips this)", base)
	// tool/test is built in a folder of this push, not as test.exe in the checkout, where a run by hand (or another agent's) may be using it
	temp, _ := os.temp_dir(context.temp_allocator)
	folder: string = fmt.tprintf("%s/odin_utilities_hook_%d", temp, os.get_pid())
	if !os.exists(folder) && os.make_directory_all(folder) != nil {
		fmt.eprintln("pre-push: could not make", folder)
		return 1
	}
	defer os.remove_all(folder)
	process, start_error := os.process_start({command = {"odin", "run", "tool/test", fmt.tprintf("-out:%s/test.exe", folder), "--", "--since", base, "--committed", "--browser", "--direct", "--jobs", "4"}, stdout = os.stdout, stderr = os.stderr})
	if start_error != nil {
		fmt.eprintln("pre-push: could not start tool/test:", start_error)
		return 1
	}
	state, wait_error := os.process_wait(process)
	if wait_error != nil || state.exit_code != 0 {
		fmt.eprintln("pre-push: a check failed, the push is stopped")
		return 1
	}
	return 0
}

commitExists :: proc(sha: string) -> bool {
	state, _, _, error := os.process_exec({command = {"git", "cat-file", "-e", fmt.tprintf("%s^{{commit}}", sha)}}, context.temp_allocator)
	return error == nil && state.exit_code == 0
}
