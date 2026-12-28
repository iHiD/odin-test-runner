package main

import "core:fmt"
import "maze"

greet :: proc(name: string) -> string {
	fmt.printf("greeting\t%s\n", name)
	return fmt.tprintf("hi %s", name)
}

main :: proc() {
	defer fmt.println("bye")
	fmt.println(greet("bob"))
	maze.move()
	fmt.print("no newline")
}
