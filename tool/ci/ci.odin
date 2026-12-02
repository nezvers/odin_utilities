// What the GitHub workflows of this repository did, read from the public API (no login, no gh): the newest runs, their jobs and steps,
// and the annotations of a failed job (that is where "configuration not supported" and the failing line of a step are written).
//
//     odin run tool/ci                      the 5 newest runs of all workflows
//     odin run tool/ci -- <workflow.yml>    the newest run of one workflow with jobs, steps and annotations
//     odin run tool/ci -- <run id>          one run by its id (the first column of the list)
//     odin run tool/ci -- <workflow.yml> --wait   the same, after waiting (up to 15 minutes) until that run is completed
//
// The API of a public repository allows 60 requests an hour without a token; a log needs a login, so a step that failed is shown by name only.
package ci

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

REPOSITORY :: "nezvers/odin_utilities"
WAIT_SECONDS :: 900
POLL_SECONDS :: 60     // every poll is one of the 60 requests an hour

main :: proc() {
	workflow: string
	wait: bool
	for arg in os.args[1:] {
		if arg == "--wait" { wait = true } else { workflow = arg }
	}
	if workflow == "" { os.exit(listRuns("")) }
	os.exit(showRun(workflow, wait))
}

// The body of a GET of the API, or "" with a message.
get :: proc(path: string) -> string {
	url: string = fmt.tprintf("https://api.github.com/repos/%s/%s", REPOSITORY, path)
	state, out, err, e := os.process_exec({command = {"curl", "-s", "-H", "Accept: application/vnd.github+json", url}}, context.temp_allocator)
	if e != nil || state.exit_code != 0 {
		fmt.eprintln("curl failed:", string(err))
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

showRun :: proc(workflow: string, wait: bool) -> int {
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
		return showJobs(run)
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
