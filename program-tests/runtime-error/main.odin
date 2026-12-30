package main

import "core:fmt"
import "maze"

pick :: proc(cells: []int, index: int) -> int {
	return cells[index]
}

main :: proc() {
	cells := []int{1, 2, 3}
	fmt.eprintln("about to move")
	maze.move()
	pick(cells, 7)
}
