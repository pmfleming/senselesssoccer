package lens

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

Command_Status :: enum {
	Exited,
	Timed_Out,
	Not_Started,
}

Command_Result :: struct {
	status:    Command_Status,
	exit_code: int,
	stdout:    string,
	stderr:    string,
	seconds:   f64,
	reason:    string, // why it did not exit by itself
}

// Runs external tools. Their output goes through files in a private temporary
// directory, so a chatty child can never block on a full pipe and the measured
// project is never written to.
Runner :: struct {
	temp_dir: string,
	timeout:  time.Duration,
	env:      []string,
	count:    int,
}

runner_init :: proc(r: ^Runner, timeout: time.Duration) -> (err: os.Error) {
	base := os.temp_directory(context.allocator) or_return
	r.temp_dir = os.make_directory_temp(base, "oqlens-*", context.allocator) or_return
	r.timeout = timeout
	inherited := os.environ(context.allocator) or_return
	env := make([dynamic]string)
	append(&env, ..inherited)
	append(&env, "NO_COLOR=1")
	r.env = env[:]
	return nil
}

runner_destroy :: proc(r: ^Runner) {
	if r.temp_dir == "" do return
	if err := os.remove_all(r.temp_dir); err != nil {
		fmt.eprintfln("oqlens: could not remove %s: %v", r.temp_dir, err)
	}
	r.temp_dir = ""
}

temp_path :: proc(r: ^Runner, suffix: string) -> string {
	r.count += 1
	return fmt.aprintf("%s/%d%s", r.temp_dir, r.count, suffix)
}

run_command :: proc(r: ^Runner, command: []string, working_dir := "") -> (result: Command_Result) {
	not_started :: proc(command: []string, err: os.Error) -> Command_Result {
		return {status = .Not_Started, reason = fmt.aprintf("could not run %s: %v", command[0], err)}
	}

	stdout_path, stderr_path := temp_path(r, ".out"), temp_path(r, ".err")
	stdout, stdout_err := os.create(stdout_path)
	if stdout_err != nil do return not_started(command, stdout_err)
	defer os.close(stdout)
	stderr, stderr_err := os.create(stderr_path)
	if stderr_err != nil do return not_started(command, stderr_err)
	defer os.close(stderr)

	started := time.tick_now()
	process, start_err := os.process_start(
		{command = command, working_dir = working_dir, env = r.env, stdout = stdout, stderr = stderr},
	)
	if start_err != nil do return not_started(command, start_err)

	state, wait_err := os.process_wait(process, r.timeout)
	if wait_err != nil || !state.exited {
		result.status = .Timed_Out
		result.reason = fmt.aprintf("%s did not finish within %.0f s", command[0], time.duration_seconds(r.timeout))
		if kill_err := os.process_kill(process); kill_err != nil {
			result.reason = fmt.aprintf("%s, and could not be stopped: %v", result.reason, kill_err)
		}
		_, _ = os.process_wait(process)
	}
	result.exit_code = state.exit_code
	result.seconds = time.duration_seconds(time.tick_since(started))
	result.stdout = read_text(stdout_path) or_else ""
	result.stderr = read_text(stderr_path) or_else ""
	return
}

read_text :: proc(path: string) -> (text: string, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	return string(data), err == nil
}

// The first line of a tool's output that says something.
first_line :: proc(text: string) -> string {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if trimmed := strings.trim_space(line); trimmed != "" do return trimmed
	}
	return ""
}
