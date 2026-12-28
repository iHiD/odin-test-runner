// The line tracer. bin/build-program.sh puts this file in the traced copy of the
// student's folder, so it joins the `main` package, and the calls that
// program/rewriter adds to main.odin need no import.
//
// It sends @line_started before each line runs, and @variable_changed after each
// change, through the interop layer, so the events stay in order with the world
// calls. The interop layer keeps events in its buffer until the next call.
//
// Every procedure here is "contextless", so a student's "contextless" procedure can call it.
package main

import "base:runtime"
import "core:fmt"
import "core:sys/posix"
import "interop"

// After this many lines the tracer sends @lines_stopped and the program carries on untraced.
@(private = "file")
LINE_LIMIT :: 10_000

__Worlds_Frame :: struct {
	name: string,
	line: int,
}

__Worlds_Inserted :: struct {
	line, column, length: int,
}

// Deeper frames are counted, and not kept.
@(private = "file")
frames: [10_000]__Worlds_Frame
@(private = "file")
depth: int
@(private = "file")
lines_sent: int
@(private = "file")
stopped: bool
// The last @line_started, and whether any event or call to another procedure has come after it.
@(private = "file")
last_line: int
@(private = "file")
quiet_since_line: bool

@(private = "file")
value_buffer: [16 * 1024]u8
@(private = "file")
event_buffer: [40 * 1024]u8

// Writes the text with the pipe's escapes into the event buffer at `at`, and returns the new end.
@(private = "file")
write_escaped :: proc "contextless" (at: int, text: string) -> int {
	n := at
	for c in transmute([]u8)text {
		if n + 2 > len(event_buffer) {
			break
		}
		switch c {
		case '\t':
			event_buffer[n], event_buffer[n + 1] = '\\', 't'
			n += 2
		case '\n':
			event_buffer[n], event_buffer[n + 1] = '\\', 'n'
			n += 2
		case '\r':
			event_buffer[n], event_buffer[n + 1] = '\\', 'r'
			n += 2
		case '\\':
			event_buffer[n], event_buffer[n + 1] = '\\', '\\'
			n += 2
		case:
			event_buffer[n] = c
			n += 1
		}
	}
	return n
}

@(private = "file")
write_raw :: proc "contextless" (at: int, text: string) -> int {
	n := min(len(text), len(event_buffer) - at)
	copy(event_buffer[at:], text[:n])
	return at + n
}

@(private = "file")
write_int :: proc "contextless" (at: int, value: int) -> int {
	digits: [24]u8
	i := len(digits)
	v := value
	negative := v < 0
	if negative {
		v = -v
	}
	for {
		i -= 1
		digits[i] = u8('0' + v % 10)
		v /= 10
		if v == 0 {
			break
		}
	}
	if negative {
		i -= 1
		digits[i] = '-'
	}
	return write_raw(at, string(digits[i:]))
}

// Sends `name<TAB>line` and then each field, escaped, with a tab before it.
__worlds_send :: proc "contextless" (name: string, line: int, fields: ..string) {
	n := write_raw(0, name)
	n = write_raw(n, "\t")
	if line > 0 {
		n = write_int(n, line)
	}
	for field in fields {
		n = write_raw(n, "\t")
		n = write_escaped(n, field)
	}
	n = write_raw(n, "\n")
	interop.event(string(event_buffer[:n]))
	quiet_since_line = false
}

// The line that is running in the innermost traced procedure, or 0 before main starts.
__worlds_current_line :: proc "contextless" () -> int {
	if depth > 0 && depth <= len(frames) {
		return frames[depth - 1].line
	}
	return 0
}

// The traced procedures that are running, innermost last.
__worlds_frames :: proc "contextless" () -> []__Worlds_Frame {
	return frames[:min(depth, len(frames))]
}

// The column in the student's main.odin of a column in the traced copy.
__worlds_student_column :: proc "contextless" (line, column: int) -> int {
	added := 0
	for e in __worlds_inserted {
		if e.line < line {
			continue
		}
		if e.line > line || column - added - e.length < e.column {
			break
		}
		added += e.length
	}
	return column - added
}

__worlds_line :: proc "contextless" (line: int) {
	if depth > 0 && depth <= len(frames) {
		frames[depth - 1].line = line
	}
	if stopped || (line == last_line && quiet_since_line) {
		return
	}
	lines_sent += 1
	if lines_sent > LINE_LIMIT {
		stopped = true
		__worlds_send("@lines_stopped", line)
		return
	}
	__worlds_send("@line_started", line)
	last_line = line
	quiet_since_line = true
}

// Reports a loop's or an `else if`'s condition line each time it is checked.
__worlds_cond :: proc "contextless" (line: int) -> bool {
	__worlds_line(line)
	return true
}

__worlds_var :: proc "contextless" (line: int, name: string, value: any) {
	if stopped {
		return
	}
	// An address means nothing to the student. A pointer to a struct or an array prints what it points to.
	#partial switch info in runtime.type_info_base(type_info_of(value.id)).variant {
	case runtime.Type_Info_Procedure, runtime.Type_Info_Multi_Pointer:
		return
	case runtime.Type_Info_Pointer:
		if (^rawptr)(value.data)^ == nil {
			__worlds_send("@variable_changed", line, name, "nil")
			return
		} else {
			#partial switch _ in runtime.type_info_base(info.elem).variant {
			case runtime.Type_Info_Struct, runtime.Type_Info_Array, runtime.Type_Info_Dynamic_Array, runtime.Type_Info_Slice, runtime.Type_Info_Map:
			case:
				return
			}
		}
	}
	context = runtime.default_context()
	text := fmt.bprintf(value_buffer[:], "%w", value)
	__worlds_send("@variable_changed", line, name, text)
}

__worlds_enter :: proc "contextless" (name: string, line: int) {
	if depth < len(frames) {
		frames[depth] = {name, line}
	}
	depth += 1
	quiet_since_line = false
}

__worlds_exit :: proc "contextless" () {
	depth -= 1
	quiet_since_line = false
}

// Sends the buffered events, before a call that ends the process at once, such as os.exit.
__worlds_flush :: proc "contextless" () {
	interop.flush()
}

// A crash kills the process before the buffered events are sent, so this
// handler sends them first and then lets the crash happen as before. When
// program/worlds_errors.odin is in the program too, its own handler does this.
@(private = "file")
on_crash :: proc "c" (sig: posix.Signal) {
	interop.flush()
	posix.signal(sig, auto_cast posix.SIG_DFL)
	posix.raise(sig)
}

@(init, private = "file")
install :: proc "contextless" () {
	when !#defined(__worlds_handles_crashes) {
		for sig in ([]posix.Signal{.SIGILL, .SIGTRAP, .SIGSEGV, .SIGBUS, .SIGFPE, .SIGABRT}) {
			posix.signal(sig, on_crash)
		}
	}
}
