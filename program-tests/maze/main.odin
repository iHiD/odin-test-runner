package main

import "core:fmt"
import "maze"

main :: proc() {
	maze.move()
	maze.turn_left()
	if maze.can_move() {
		maze.move()
	}
	fmt.println("Finished")
}
