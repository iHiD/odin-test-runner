package main

import "maze"

walk :: proc(steps: int) -> int {
	total := 0
	for i in 0 ..< steps do maze.move()
	total = steps * 2
	return total
}

main :: proc() {
	steps := walk(2)
	maze.turn_left(); maze.move()
	if maze.can_move() do steps += 1
	count := 0
	for count < 20000 {
		count += 1
	}
}
