package main

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

// The machine, and how busy it was.

Host :: struct {
	cpu, kernel, governor: string,
	threads: int,
	on_mains: string,
}

read_text :: proc(path: string) -> string {
	text, err := os.read_entire_file(path, context.allocator)
	return strings.trim_space(string(text)) if err == nil else ""
}

read_host :: proc() -> (h: Host) {
	h.kernel = read_text("/proc/sys/kernel/osrelease")
	h.governor = read_text("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")
	info := read_text("/proc/cpuinfo")
	for line in strings.split_lines_iterator(&info) {
		if strings.has_prefix(line, "model name") {
			h.threads += 1
			h.cpu = strings.trim_space(line[strings.index_byte(line, ':') + 1:])
		}
	}
	h.on_mains = "unknown"
	if supplies, err := os.read_directory_by_path("/sys/class/power_supply", -1, context.allocator); err == nil {
		for s in supplies {
			if read_text(fmt.tprintf("%s/type", s.fullpath)) != "Mains" do continue
			h.on_mains = "yes" if read_text(fmt.tprintf("%s/online", s.fullpath)) == "1" else "no"
		}
	}
	return
}

load_average :: proc() -> f64 {
	f := strings.fields(read_text("/proc/loadavg"))
	return strconv.parse_f64(f[0]) or_else 0 if len(f) > 0 else 0
}

// Microseconds since boot in which at least one task waited for a processor.
// Unlike the load average this says whether work was actually delayed.
cpu_stall_us :: proc() -> i64 {
	text := read_text("/proc/pressure/cpu")
	at := strings.index(text, "total=")
	if at < 0 do return 0
	line := text[at + len("total="):]
	if end := strings.index_byte(line, '\n'); end >= 0 do line = line[:end]
	return strconv.parse_i64(line) or_else 0
}

// The same calculation every time: when it takes longer, the machine is
// slower, whatever the reason (other work, heat, a lower clock).
control_ms :: proc() -> f64 {
	best := max(f64)
	for _ in 0 ..< 5 {
		start := time.tick_now()
		h := u64(0xcbf29ce484222325)
		for i in 0 ..< u64(3_000_000) do h = (h ~ (i & 255)) * 0x100000001b3
		took := time.duration_milliseconds(time.tick_since(start))
		if h != 0 do best = min(best, took) // uses h, so the loop stays
	}
	return best
}

sha256 :: proc(bytes: []u8) -> string {
	return string(hex.encode(hash.hash_bytes(.SHA256, bytes)))
}

sha256_file :: proc(path: string) -> string {
	bytes, err := os.read_entire_file(path, context.allocator)
	defer delete(bytes)
	return sha256(bytes) if err == nil else ""
}
