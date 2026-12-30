package interop

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:strconv"
import "core:strings"

@(private)
calls: ^libc.FILE
@(private)
replies: ^libc.FILE
@(private)
reply_buffer: [4096]u8

// Sends a call with the line of the student's code that made it, and returns the reply's value.
// The value lasts until the next call.
exec :: proc(name: string, loc: runtime.Source_Code_Location, args: ..any) -> string {
	buffer: [4096]u8
	call := strings.builder_from_bytes(buffer[:])
	fmt.sbprintf(&call, "%s\t%d", name, loc.line)
	for arg in args {
		fmt.sbprintf(&call, "\t%v", arg)
	}
	strings.write_byte(&call, '\n')
	return send(strings.to_string(call))
}

// Sends an event, such as "@line_started\t12\n", on the calls pipe. A runner's
// tracer sends its events here, so they stay in order with the calls. Events
// wait in a buffer until the next call, flush or the end of the program.
event :: proc "contextless" (text: string) {
	if calls != nil {
		libc.fwrite(raw_data(text), 1, len(text), calls)
	}
}

// Sends the events in the buffer, before something that ends the program at once.
flush :: proc "contextless" () {
	if calls != nil {
		libc.fflush(calls)
	}
}

// Copies a reply's value, so that it lasts until the program ends.
keep :: proc(value: string) -> string {
	return strings.clone(value, runtime.heap_allocator())
}

// Reads the number in a reply.
number :: proc(value: string) -> int {
	parsed, _ := strconv.parse_int(value, 10)
	return parsed
}

@(private)
send :: proc(call: string) -> string {
	libc.fwrite(raw_data(call), 1, len(call), calls)
	libc.fflush(calls)

	if libc.fgets(cast([^]u8)&reply_buffer[0], len(reply_buffer), replies) == nil {
		stop(1)
	}
	reply := strings.trim_right(string(cstring(&reply_buffer[0])), "\n")

	status, value := reply, ""
	if tab := strings.index_byte(reply, '\t'); tab >= 0 {
		status, value = reply[:tab], reply[tab + 1:]
	}
	if status == "done" {
		stop(0)
	}
	if status != "ok" {
		stop(1)
	}
	return value
}

// _Exit doesn't unwind, so no defer in the student's code runs after it.
@(private)
stop :: proc(code: i32) -> ! {
	libc.fflush(nil)
	libc._Exit(code)
}

// The program reports that it started before main runs, even if it never makes a call.
@(init, private)
connect :: proc "contextless" () {
	context = runtime.default_context()
	calls_path := libc.getenv("INTEROP_CALLS")
	replies_path := libc.getenv("INTEROP_REPLIES")
	if calls_path != nil {
		calls = libc.fopen(calls_path, "w")
	}
	if calls != nil && replies_path != nil {
		replies = libc.fopen(replies_path, "r")
	}
	if calls == nil || replies == nil {
		libc.fprintf(libc.stderr, "INTEROP_CALLS and INTEROP_REPLIES must name the two pipes.\n")
		libc._Exit(1)
	}
	send("program_started\t0\n")
}
