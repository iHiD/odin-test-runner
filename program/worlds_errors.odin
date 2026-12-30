// Sends a run-time error as @error_raised, with @error_frame_added for each
// frame the line tracer knows. bin/build-program.sh puts this file in the
// student's folder, so it joins the `main` package.
//
// Every run-time check in Odin (bounds, panic, assert, type assertions) writes
// one line, `path(line:column) message`, to error output, and then traps.
// bin/run-program.sh points the program's error output at the file named in
// WORLDS_STDERR, so the handler can read that line, and copies the file to
// error output when the program has ended.
package main

import "base:runtime"
import "core:c/libc"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

// The line tracer leaves crashes to this file when it is in the program too.
__worlds_handles_crashes :: true

@(private = "file")
signal_stack: [64 * 1024]u8
@(private = "file")
stderr_text: [16 * 1024]u8
@(private = "file")
event: [32 * 1024]u8
@(private = "file")
event_length: int

@(private = "file")
add :: proc(text: string, escape := false) {
	for c in transmute([]u8)text {
		if event_length + 2 > len(event) {
			return
		}
		replacement: u8 = 0
		if escape {
			switch c {
			case '\t':
				replacement = 't'
			case '\n':
				replacement = 'n'
			case '\r':
				replacement = 'r'
			case '\\':
				replacement = '\\'
			}
		}
		if replacement != 0 {
			event[event_length], event[event_length + 1] = '\\', replacement
			event_length += 2
		} else {
			event[event_length] = c
			event_length += 1
		}
	}
}

@(private = "file")
add_int :: proc(value: int) {
	if value <= 0 {
		return
	}
	digits: [24]u8
	add(strconv.write_int(digits[:], i64(value), 10))
}

// The last line the runtime wrote before it trapped, from the error output file.
@(private = "file")
runtime_message :: proc() -> string {
	path := libc.getenv("WORLDS_STDERR")
	if path == nil {
		return ""
	}
	fd := posix.open(path, {})
	if fd < 0 {
		return ""
	}
	defer posix.close(fd)
	// Only the end of the file is needed.
	size := posix.lseek(fd, 0, .END)
	start := max(i64(size) - i64(len(stderr_text)), 0)
	posix.lseek(fd, posix.off_t(start), .SET)
	n := posix.read(fd, &stderr_text[0], len(stderr_text))
	text := strings.trim_right(string(stderr_text[:max(n, 0)]), "\n")
	if i := strings.last_index_byte(text, '\n'); i >= 0 {
		text = text[i + 1:]
	}
	// The program runs in its folder, so the folder's path can go, as the caller removes it from error output.
	folder: [4096]u8
	if posix.getcwd(raw_data(folder[:]), len(folder)) != nil {
		prefix := string(cstring(raw_data(folder[:])))
		if strings.has_prefix(text, prefix) && len(text) > len(prefix) && text[len(prefix)] == '/' {
			text = text[len(prefix) + 1:]
		}
	}
	return text
}

@(private = "file")
on_crash :: proc "c" (sig: posix.Signal) {
	// The interop layer's buffer can hold events, which come before the error.
	libc.fflush(nil)
	context = runtime.default_context()
	if sig != .SIGTERM {
		send_error(sig)
	}
	posix.signal(sig, auto_cast posix.SIG_DFL)
	posix.raise(sig)
}

@(private = "file")
send_error :: proc(sig: posix.Signal) {
	raw := runtime_message()
	line, column := 0, 0
	type, message, runtime_text := "", "", ""
	// `path/main.odin(7:12) Index 7 is out of range 0..<3`
	if open := strings.index(raw, ".odin("); open >= 0 {
		if close := strings.index_byte(raw[open:], ')'); close >= 0 {
			file := raw[:open + 5]
			position := raw[open + 6:open + close]
			message = strings.trim_space(raw[open + close + 1:])
			runtime_text = message
			if file == "main.odin" || strings.has_suffix(file, "/main.odin") {
				if colon := strings.index_byte(position, ':'); colon >= 0 {
					line = strconv.parse_int(position[:colon]) or_else 0
					column = strconv.parse_int(position[colon + 1:]) or_else 0
				}
			}
		}
	}
	switch {
	case strings.has_prefix(message, "panic: "):
		type, message = "panic", message[len("panic: "):]
	case message == "panic":
		type, message = "panic", ""
	case strings.has_prefix(message, "runtime assertion: "):
		type, message = "assertion", message[len("runtime assertion: "):]
	case message == "runtime assertion":
		type, message = "assertion", ""
	case strings.has_prefix(message, "Index "), strings.has_prefix(message, "Invalid slice indices"):
		type = "bounds_check"
	case strings.has_prefix(message, "Invalid type assertion"):
		type = "type_assertion"
	case message == "":
		// A crash with no message, such as reading through a nil pointer, has only its signal.
		raw = ""
		#partial switch sig {
		case .SIGSEGV, .SIGBUS:
			type, message = "segmentation_fault", "The program read or wrote memory that it can't use."
		case .SIGFPE:
			type, message = "arithmetic_error", "Division by zero."
		case:
			type = "crash"
		}
	}

	when #defined(__worlds_current_line) {
		if line == 0 {
			line = __worlds_current_line()
		}
	}
	when #defined(__worlds_student_column) {
		if column > 0 {
			column = __worlds_student_column(line, column)
		}
	}

	event_length = 0
	add("@error_raised\truntime\t")
	add_int(line)
	add("\t")
	add(type, true)
	add("\t")
	add(message, true)
	add("\tfile\tmain.odin")
	if column > 0 {
		add("\tstart_column\t")
		add_int(column)
	}
	// raw names main.odin with the column in the student's own file.
	if line > 0 && column > 0 && runtime_text != "" {
		add("\traw\tmain.odin(")
		add_int(line)
		add(":")
		add_int(column)
		add(") ")
		add(runtime_text, true)
	} else if raw != "" {
		add("\traw\t")
		add(raw, true)
	}
	add("\n")
	// The line tracer, when it is in the program, knows the frames. The innermost one is on the error's line.
	when #defined(__worlds_frames) {
		// Deep recursion can leave thousands of frames. The innermost ones and the outermost one are sent.
		MAX_FRAMES :: 100
		frames := __worlds_frames()
		for i := len(frames) - 1; i >= 0; i -= 1 {
			if i > 0 && len(frames) - i > MAX_FRAMES - 1 {
				continue
			}
			add("@error_frame_added\t")
			add_int(line if i == len(frames) - 1 && line > 0 else frames[i].line)
			add("\tmain.odin\t")
			add(frames[i].name, true)
			add("\n")
		}
	}

	calls := libc.getenv("INTEROP_CALLS")
	if calls == nil {
		return
	}
	fd := posix.open(calls, {.WRONLY})
	if fd >= 0 {
		posix.write(fd, &event[0], uint(event_length))
		posix.close(fd)
	}
}

@(init, private = "file")
install_crash_handler :: proc "contextless" () {
	// A stack overflow leaves no stack for the handler, so it has its own.
	stack := posix.stack_t {
		ss_sp   = &signal_stack[0],
		ss_size = len(signal_stack),
	}
	posix.sigaltstack(&stack, nil)
	action := posix.sigaction_t {
		sa_handler = on_crash,
		sa_flags   = {.ONSTACK},
	}
	for sig in ([]posix.Signal{.SIGILL, .SIGTRAP, .SIGSEGV, .SIGBUS, .SIGFPE, .SIGABRT, .SIGTERM}) {
		posix.sigaction(sig, &action, nil)
	}
}
