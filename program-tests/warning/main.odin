package main

import "maze"

@(deprecated="use maze.move")
step :: proc() { maze.move() }

main :: proc() {
	step()
}
