package main

import "core:fmt"

// With no interop package in the folder, the traced copy can't build, so the plain program runs.
main :: proc() {
	fmt.println("plain")
}
