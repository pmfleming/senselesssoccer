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

// How many children run at once. The compiler is itself parallel, so a few are
// enough to stop waiting without taking over the machine.
MAX_PARALLEL :: 4

run_command :: proc(r: ^Runner, command: []string) -> Command_Result {
	running := start_command(r, command)
	return finish_command(r, &running)
}

// Runs independent commands, a few at a time. Results keep the input order.
run_commands :: proc(r: ^Runner, commands: [][]string) -> []Command_Result {
	results := make([]Command_Result, len(commands))
	running := make([]Running_Command, len(commands))
	for command, i in commands {
		if i >= MAX_PARALLEL do results[i - MAX_PARALLEL] = finish_command(r, &running[i - MAX_PARALLEL])
		running[i] = start_command(r, command)
	}
	for i in max(len(commands) - MAX_PARALLEL, 0) ..< len(commands) do results[i] = finish_command(r, &running[i])
	return results
}

@(private = "file")
Running_Command :: struct {
	name:                     string,
	process:                  os.Process,
	started:                  time.Tick,
	stdout_path, stderr_path: string,
	failure:                  string, // why it never started
}

@(private = "file")
start_command :: proc(r: ^Runner, command: []string) -> (running: Running_Command) {
	running.name = command[0]
	running.stdout_path, running.stderr_path = temp_path(r, ".out"), temp_path(r, ".err")
	running.started = time.tick_now()
	process, err := start_process(command, r.env, running.stdout_path, running.stderr_path)
	if err != nil do running.failure = fmt.aprintf("could not run %s: %v", command[0], err)
	running.process = process
	return
}

@(private = "file")
start_process :: proc(command, env: []string, stdout_path, stderr_path: string) -> (process: os.Process, err: os.Error) {
	stdout := os.create(stdout_path) or_return
	defer os.close(stdout) // the child has its own handle
	stderr := os.create(stderr_path) or_return
	defer os.close(stderr)
	return os.process_start({command = command, env = env, stdout = stdout, stderr = stderr})
}

@(private = "file")
finish_command :: proc(r: ^Runner, running: ^Running_Command) -> (result: Command_Result) {
	if running.failure != "" do return {status = .Not_Started, reason = running.failure}
	// Killing pid 0 would signal our own process group.
	if running.process.pid <= 0 do return {status = .Not_Started, reason = fmt.aprintf("%s has no process id", running.name)}
	remaining := max(r.timeout - time.tick_since(running.started), time.Millisecond)
	state, wait_err := os.process_wait(running.process, remaining)
	if wait_err != nil || !state.exited {
		result.status = .Timed_Out
		result.reason = fmt.aprintf("%s did not finish within %.0f s", running.name, time.duration_seconds(r.timeout))
		if kill_err := os.process_kill(running.process); kill_err != nil {
			result.reason = fmt.aprintf("%s, and could not be stopped: %v", result.reason, kill_err)
		}
		_, _ = os.process_wait(running.process)
	}
	result.exit_code = state.exit_code
	result.seconds = time.duration_seconds(time.tick_since(running.started))
	result.stdout = read_text(running.stdout_path) or_else ""
	result.stderr = read_text(running.stderr_path) or_else ""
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
