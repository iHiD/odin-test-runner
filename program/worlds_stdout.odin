// Sends each print as @stdout_written with the line that printed it.
// bin/build-program.sh puts this file in the traced copy, beside
// program/worlds_trace.odin, which knows the line that is running.
//
// fmt's prints write to os.stdout once for each print, so pointing os.stdout at
// a File of our own gives one event for each print. Writes that bypass
// os.stdout, such as libc's printf, reach standard output with no line.
package main

import "base:runtime"
import "core:io"
import "core:os"

@(private = "file")
hooked: os.File

@(private = "file")
stream_proc :: proc(
	data: rawptr,
	mode: os.File_Stream_Mode,
	p: []byte,
	offset: i64,
	whence: io.Seek_From,
	allocator: runtime.Allocator,
) -> (
	n: i64,
	err: os.Error,
) {
	#partial switch mode {
	case .Write:
		__worlds_send("@stdout_written", __worlds_current_line(), string(p))
		return i64(len(p)), nil
	case .Flush:
		return 0, nil
	case .Query:
		return io.query_utility({.Write, .Flush, .Query})
	}
	return 0, .Unsupported
}

// Odin runs this after core:os has set up its own stdout, because this package imports core:os.
@(init, private = "file")
hook_stdout :: proc "contextless" () {
	hooked.stream = {
		procedure = stream_proc,
	}
	os.stdout = &hooked
}
