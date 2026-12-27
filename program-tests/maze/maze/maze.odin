package maze

import "../interop"

// Each procedure's last parameter fills itself in with the place in the code that calls it.

// Moves the character one cell forward.
move :: proc(loc := #caller_location) {
	interop.exec("move", loc)
}

// Turns the character 90 degrees to its left.
turn_left :: proc(loc := #caller_location) {
	interop.exec("turn_left", loc)
}

// Turns the character 90 degrees to its right.
turn_right :: proc(loc := #caller_location) {
	interop.exec("turn_right", loc)
}

// Says whether the cell ahead of the character is free.
can_move :: proc(loc := #caller_location) -> bool {
	return interop.exec("can_move", loc) == "true"
}

// Says whether the cell to the character's left is free.
can_turn_left :: proc(loc := #caller_location) -> bool {
	return interop.exec("can_turn_left", loc) == "true"
}

// Says whether the cell to the character's right is free.
can_turn_right :: proc(loc := #caller_location) -> bool {
	return interop.exec("can_turn_right", loc) == "true"
}
