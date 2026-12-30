package tty_fixture

// A stand-in terminal program with a known response time: it draws every
// 10 ms, and shows a key press after a chosen number of further frames.
//   tty [delay-frames] [frames]        without `frames` it runs until 'q'

import oplens "../../probe"
import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sys/posix"
import "core:time"

main :: proc() {
	oplens.begin()
	defer oplens.finish()
	delay := strconv.parse_int(os.args[1]) or_else 0 if len(os.args) > 1 else 0
	limit := strconv.parse_int(os.args[2]) or_else 0 if len(os.args) > 2 else 0

	tty := posix.open("/dev/tty", {.RDWR, .NOCTTY, .NONBLOCK})
	if tty < 0 do os.exit(3)
	saved: posix.termios
	posix.tcgetattr(tty, &saved)
	raw := saved
	raw.c_lflag -= {.ECHO, .ICANON}
	raw.c_oflag -= {.OPOST}
	posix.tcsetattr(tty, .TCSANOW, &raw)
	defer posix.tcsetattr(tty, .TCSANOW, &saved)

	send :: proc(tty: posix.FD, s: string) { posix.write(tty, raw_data(s), len(s)) }
	send(tty, "\e[c")

	// An image that only a terminal can remove.
	name := fmt.ctprintf("/oplens-fixture-%d", posix.getpid())
	fd := posix.shm_open(name, {.RDWR, .CREAT, .EXCL}, {.IRUSR, .IWUSR})
	pixel := os.get_env("PIXEL", context.allocator)
	posix.write(fd, raw_data(pixel), len(pixel))
	posix.close(fd)
	send(tty, fmt.tprintf("\e[?2026h\e_Ga=T,t=s,i=1,s=1,v=1,f=24;%s\e\\\e[?2026l", base64.encode(transmute([]u8)string(name), allocator = context.temp_allocator)))

	defer send(tty, "\e[?2026l")

	on, shown, answered := false, false, false
	blinks := os.get_env("BLINK", context.allocator) != ""
	due := 0
	for n := 0; limit == 0 || n < limit; n += 1 {
		oplens.frame()
		oplens.phase(.Wait)
		time.sleep(10 * time.Millisecond)
		oplens.phase(.Input)
		buffer: [256]u8
		got := posix.read(tty, raw_data(buffer[:]), len(buffer))
		for b in buffer[:max(got, 0)] {
			switch b {
			case 'q': return
			case 'p': on = !on; due = n + delay
			case '?': answered = true // the reply to the query above
			}
		}
		if on != shown && n >= due do shown = on
		if blinks do shown = n % 40 >= 30
		if n > 20 && !answered do os.exit(4)
		oplens.phase(.Write)
		text := fmt.tprintf("\e[?2026h\e[1;1H%s\e[?2026l", "PAUSED" if shown else "......")
		oplens.output(len(text))
		send(tty, text)
		oplens.delivered()
		free_all(context.temp_allocator)
	}
}
