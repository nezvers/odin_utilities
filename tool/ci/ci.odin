// What the GitHub workflows of this repository did: the newest runs, their jobs and steps, and the annotations of a failed job (that is
// where "configuration not supported" is written). With the GitHub CLI installed and logged in (`gh auth login`) the calls carry the token
// (5000 requests an hour) and --log / --rerun work; without it the public API is used (no login, 60 requests an hour).
//
//     odin run tool/ci                      the 5 newest runs of all workflows
//     odin run tool/ci -- <workflow.yml>    the newest run of one workflow with jobs, steps and annotations
//     odin run tool/ci -- <run id>          one run by its id (the first column of the list)
//     odin run tool/ci -- <workflow.yml> --wait   the same, after waiting (up to 15 minutes) until that run is completed
//     odin run tool/ci -- --head [revision] every run of the commit that is checked out or of the revision (what a push started), waiting until they are all completed
//     odin run tool/ci -- <workflow.yml> --log    also the log of the failed steps (needs gh)
//     odin run tool/ci -- <workflow.yml> --rerun  runs the newest run again (needs gh), for a job that was never given a runner
package ci

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import capture "../../process_capture"

REPOSITORY :: "nezvers/odin_utilities"
WAIT_SECONDS :: 900
POLL_SECONDS :: 30

main :: proc() {
	workflow: string
	wait, log, rerun, head: bool
	for arg in os.args[1:] {
		switch arg {
		case "--wait":  wait = true
		case "--log":   log = true
		case "--rerun": rerun = true
		case "--head":  head = true
		case:           workflow = arg
		}
	}
	findGh()
	if (log || rerun) && gh == "" { fmt.eprintln("--log and --rerun need the GitHub CLI, logged in: gh auth login"); os.exit(2) }
	if head { os.exit(showHead(log, workflow if workflow != "" else "HEAD")) }
	if workflow == "" { os.exit(listRuns("")) }
	os.exit(showRun(workflow, wait, log, rerun))
}

// The GitHub CLI when it is in PATH or in its usual Windows folder and logged in, else "".
gh: string

findGh :: proc() {
	for candidate in ([]string{"gh", "C:/Program Files/GitHub CLI/gh.exe"}) {
		state, _, _, e := capture.Exec({command = {candidate, "auth", "status"}}, context.temp_allocator)
		if e == nil && state.exit_code == 0 { gh = candidate; return }
	}
}

// The body of a GET of the API, or "" with a message.
get :: proc(path: string) -> string {
	url: string = fmt.tprintf("https://api.github.com/repos/%s/%s", REPOSITORY, path)
	command: []string = {"curl", "-s", "-H", "Accept: application/vnd.github+json", url}
	if gh != "" { command = {gh, "api", fmt.tprintf("repos/%s/%s", REPOSITORY, path)} }
	state, out, err, e := capture.Exec({command = command}, context.temp_allocator)
	if e != nil || state.exit_code != 0 {
		fmt.eprintln("request failed:", string(err))
		return ""
	}
	return string(out)
}

parse :: proc(body: string) -> (object: json.Object, ok: bool) {
	value, e := json.parse(transmute([]u8)body, allocator = context.temp_allocator)
	if e != nil { return {}, false }
	object, ok = value.(json.Object)
	if message, has := object["message"].(string); has {
		fmt.eprintln("GitHub says:", message)
		return {}, false
	}
	return
}

text :: proc(object: json.Object, key: string) -> string {
	if s, ok := object[key].(string); ok { return s }
	return "-"
}

// Ids are JSON numbers, so floats in the parsed value.
id :: proc(object: json.Object) -> i64 {
	if f, ok := object["id"].(json.Float); ok { return i64(f) }
	return 0
}

listRuns :: proc(workflow: string) -> int {
	path: string = "actions/runs?per_page=5" if workflow == "" else fmt.tprintf("actions/workflows/%s/runs?per_page=5", workflow)
	object, ok := parse(get(path))
	if !ok { return 1 }
	runs, _ := object["workflow_runs"].(json.Array)
	for r in runs {
		run := r.(json.Object)
		fmt.printfln("%d  %-24s %-10s %-10s %s  %s", id(run), text(run, "name"), text(run, "status"), text(run, "conclusion"), text(run, "created_at"), text(run, "display_title"))
	}
	return 0
}

showRun :: proc(workflow: string, wait, log, rerun: bool) -> int {
	deadline: time.Time = time.time_add(time.now(), WAIT_SECONDS * time.Second)
	for {
		run: json.Object
		if _, numeric := strconv.parse_i64(workflow); numeric {
			object, ok := parse(get(fmt.tprintf("actions/runs/%s", workflow)))
			if !ok { return 1 }
			run = object
		} else {
			object, ok := parse(get(fmt.tprintf("actions/workflows/%s/runs?per_page=1", workflow)))
			if !ok { return 1 }
			runs, _ := object["workflow_runs"].(json.Array)
			if len(runs) == 0 { fmt.eprintln("no run of", workflow); return 1 }
			run = runs[0].(json.Object)
		}
		status: string = text(run, "status")
		if wait && status != "completed" && time.diff(time.now(), deadline) > 0 {
			fmt.printfln("run %d is %s ...", id(run), status)
			time.sleep(POLL_SECONDS * time.Second)
			continue
		}
		fmt.printfln("run %d  %s  %s  %s  %s", id(run), text(run, "name"), status, text(run, "conclusion"), text(run, "display_title"))
		code: int = showJobs(run)
		if log && code != 0 {
			state, out, _, _ := capture.Exec({command = {gh, "run", "view", fmt.tprintf("%d", id(run)), "--log-failed", "-R", REPOSITORY}}, context.temp_allocator)
			if state.exit_code == 0 { fmt.println(string(out)) } else { fmt.eprintln("no log of the failed steps (a job that never started has none)") }
		}
		if rerun {
			state, _, err, _ := capture.Exec({command = {gh, "run", "rerun", fmt.tprintf("%d", id(run)), "-R", REPOSITORY}}, context.temp_allocator)
			fmt.println("rerun asked" if state.exit_code == 0 else string(err))
		}
		return code
	}
}

showJobs :: proc(run: json.Object) -> int {
	url: string = text(run, "jobs_url")
	prefix: string = fmt.tprintf("https://api.github.com/repos/%s/", REPOSITORY)
	if !strings.has_prefix(url, prefix) { return 1 }
	object, ok := parse(get(url[len(prefix):]))
	if !ok { return 1 }
	failed: bool
	jobs, _ := object["jobs"].(json.Array)
	for j in jobs {
		job := j.(json.Object)
		fmt.printfln("  job %s: %s %s on %s", text(job, "name"), text(job, "status"), text(job, "conclusion"), text(job, "runner_name"))
		steps, _ := job["steps"].(json.Array)
		for s in steps {
			step := s.(json.Object)
			fmt.printfln("    %-40s %s", text(step, "name"), text(step, "conclusion"))
		}
		if text(job, "conclusion") != "success" {
			failed = true
			checkRun: string = text(job, "check_run_url")
			if strings.has_prefix(checkRun, prefix) { showAnnotations(checkRun[len(prefix):]) }
		}
	}
	return 1 if failed else 0
}

showAnnotations :: proc(checkRunPath: string) {
	value, e := json.parse(transmute([]u8)get(fmt.tprintf("%s/annotations", checkRunPath)), allocator = context.temp_allocator)
	if e != nil { return }
	list, _ := value.(json.Array)
	for a in list {
		annotation := a.(json.Object)
		fmt.printfln("    annotation: %s (%s)", text(annotation, "message"), text(annotation, "path"))
	}
}

// The runs of the commit that is checked out, after a push: GitHub needs a moment to start them (a workflow whose paths the push did not
// touch has none), so wait for the first one to appear, then until every run is completed. Exit 1 when one did not succeed.
showHead :: proc(log: bool, revision: string) -> int {
	state, out, _, e := capture.Exec({command = {"git", "rev-parse", revision}}, context.temp_allocator)
	if e != nil || state.exit_code != 0 { fmt.eprintln("not in a git checkout"); return 2 }
	sha: string = strings.trim_space(string(out))
	deadline: time.Time = time.time_add(time.now(), WAIT_SECONDS * time.Second)
	appear: time.Time = time.time_add(time.now(), 60 * time.Second)
	for {
		object, ok := parse(get(fmt.tprintf("actions/runs?head_sha=%s", sha)))
		if !ok { return 1 }
		runs, _ := object["workflow_runs"].(json.Array)
		pending: bool
		for r in runs { if text(r.(json.Object), "status") != "completed" { pending = true } }
		if len(runs) == 0 && time.diff(time.now(), appear) > 0 { time.sleep(5 * time.Second); continue }
		if pending && time.diff(time.now(), deadline) > 0 {
			fmt.printfln("%d run(s) of %s, waiting ...", len(runs), sha[:7])
			time.sleep(POLL_SECONDS * time.Second)
			continue
		}
		if len(runs) == 0 { fmt.println("no workflow ran for", sha[:7]); return 0 }
		code: int
		for r in runs {
			run := r.(json.Object)
			fmt.printfln("run %d  %s  %s  %s", id(run), text(run, "name"), text(run, "status"), text(run, "conclusion"))
			if showJobs(run) != 0 {
				code = 1
				if log && gh != "" {
					_, logs, _, _ := capture.Exec({command = {gh, "run", "view", fmt.tprintf("%d", id(run)), "--log-failed", "-R", REPOSITORY}}, context.temp_allocator)
					fmt.println(string(logs))
				}
			}
		}
		return code
	}
}
