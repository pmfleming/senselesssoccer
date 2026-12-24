package ui

import "core:sys/posix"

show :: proc() {
	_ = posix.getpid()
}
