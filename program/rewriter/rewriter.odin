// Writes a copy of main.odin with calls to the line tracer (program/worlds_trace.odin) added.
//
// Usage: worlds-rewrite <main.odin> <folder>
//
// It writes <folder>/main.odin and <folder>/worlds_columns.odin. The rewriter
// only adds text on the line it belongs to, so every line keeps its number.
// worlds_columns.odin lists what was added on each line, so the tracer can give
// a run-time error the column it has in the student's own file.
//
// For a procedure like this:
//
//	walk :: proc(steps: int) -> int {
//		total := 0
//		for i := 0; i < steps; i += 1 {
//
// the copy has:
//
//	walk :: proc(steps: int) -> int {__worlds_enter("walk", 7); defer __worlds_exit(); __worlds_var(7, "steps", steps);
//		__worlds_line(8); total := 0; __worlds_var(8, "total", total)
//		for __worlds_cond(9) && (i < steps) { __worlds_var(9, "i", i);
package rewriter

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:slice"
import "core:strings"

Edit :: struct {
	offset: int,
	// How many bytes of the original the edit replaces. Most edits replace nothing.
	remove: int,
	text:   string,
	order:  int,
}

edits: [dynamic]Edit
source: string
// The procedure each named procedure literal belongs to, for the frames of a run-time error.
proc_names: map[^ast.Proc_Lit]string
// Imported package names, which can't be passed to the tracer as values.
packages: map[string]bool

add :: proc(offset: int, text: string, remove := 0) {
	append(&edits, Edit{offset, remove, text, len(edits)})
}

// The variable that an assignment to `p.x`, `xs[i]` or `p^.x` changes, and whether it is reached through a pointer.
root :: proc(e: ^ast.Expr) -> (name: string, through_pointer: bool) {
	#partial switch v in e.derived_expr {
	case ^ast.Ident:
		return v.name, false
	case ^ast.Selector_Expr:
		return root(v.expr)
	case ^ast.Index_Expr:
		return root(v.expr)
	case ^ast.Slice_Expr:
		return root(v.expr)
	case ^ast.Paren_Expr:
		return root(v.expr)
	case ^ast.Deref_Expr:
		name, _ = root(v.expr)
		return name, true
	}
	return "", false
}

// A call that reports the variable's value, or "" if the name is one the tracer can't take.
report :: proc(line: int, e: ^ast.Expr) -> string {
	name, through_pointer := root(e)
	if name == "" || name == "_" || name == "context" || packages[name] {
		return ""
	}
	value := fmt.tprintf("%s^", name) if through_pointer else name
	return fmt.tprintf("__worlds_var(%d, %q, %s)", line, name, value)
}

append_report :: proc(list: ^[dynamic]string, line: int, e: ^ast.Expr) {
	text := report(line, e)
	if text == "" {
		return
	}
	for existing in list {
		if existing == text {
			return
		}
	}
	append(list, text)
}

// Odin's parameters can't be assigned, so a call changes a caller's local only through `&x`.
// This finds every `&x` passed to a call in the expression, outside any procedure literal.
Address_Args :: struct {
	line: int,
	list: ^[dynamic]string,
}

visit_address_args :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return v
	}
	state := (^Address_Args)(v.data)
	#partial switch n in node.derived {
	case ^ast.Proc_Lit:
		return nil
	case ^ast.Call_Expr:
		for arg in n.args {
			value := arg
			if field, ok := arg.derived_expr.(^ast.Field_Value); ok {
				value = field.value
			}
			if u, ok := value.derived_expr.(^ast.Unary_Expr); ok && u.op.text == "&" && u.expr != nil {
				append_report(state.list, state.line, u.expr)
			}
		}
	}
	return v
}

add_address_args :: proc(list: ^[dynamic]string, line: int, node: ^ast.Node) {
	if node == nil {
		return
	}
	state := Address_Args{line, list}
	v := ast.Visitor{visit = visit_address_args, data = &state}
	ast.walk(&v, node)
}

// os.exit leaves the process with no flush, so the tracer sends its buffered events first.
calls_exit :: proc(node: ^ast.Node) -> bool {
	found := false
	visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil {
			return v
		}
		#partial switch n in node.derived {
		case ^ast.Proc_Lit:
			return nil
		case ^ast.Call_Expr:
			name := ""
			#partial switch callee in n.expr.derived_expr {
			case ^ast.Ident:
				name = callee.name
			case ^ast.Selector_Expr:
				if callee.field != nil {
					name = callee.field.name
				}
			}
			if name == "exit" || name == "_exit" || name == "_Exit" || name == "abort" {
				(^bool)(v.data)^ = true
			}
		}
		return v
	}
	v := ast.Visitor{visit = visit, data = &found}
	ast.walk(&v, node)
	return found
}

// What the statement changes, as calls to send after it.
changes :: proc(s: ^ast.Stmt, line: int) -> [dynamic]string {
	after: [dynamic]string
	#partial switch v in s.derived_stmt {
	case ^ast.Value_Decl:
		if !v.is_mutable {
			break
		}
		for name, i in v.names {
			if len(v.values) > 0 {
				value := v.values[i] if len(v.values) == len(v.names) else v.values[0]
				if _, undefined := value.derived_expr.(^ast.Undef); undefined {
					continue
				}
				if _, is_proc := value.derived_expr.(^ast.Proc_Lit); is_proc {
					continue
				}
			}
			append_report(&after, line, name)
		}
		for value in v.values {
			add_address_args(&after, line, value)
		}
	case ^ast.Assign_Stmt:
		for e in v.lhs {
			append_report(&after, line, e)
		}
		for value in v.rhs {
			add_address_args(&after, line, value)
		}
	case ^ast.Expr_Stmt:
		add_address_args(&after, line, v.expr)
	}
	return after
}

is_label :: proc(s: string) -> bool {
	if len(s) < 2 || s[len(s) - 1] != ':' {
		return false
	}
	for c in s[:len(s) - 1] {
		if !(c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) {
			return false
		}
	}
	return true
}

// A label (`outer:`) or a tag (`#partial`, `#no_bounds_check`) comes before a
// statement's position, so its line call goes before them.
stmt_start :: proc(s: ^ast.Stmt) -> int {
	start := s.pos.offset
	i := start
	for i > 0 && source[i - 1] != '\n' {
		i -= 1
	}
	for i < start && (source[i] == ' ' || source[i] == '\t') {
		i += 1
	}
	prefix := strings.trim_space(source[i:start])
	if prefix == "" {
		return i
	}
	for word in strings.fields(prefix, context.temp_allocator) {
		if !(is_label(word) || (len(word) > 1 && word[0] == '#')) {
			return start
		}
	}
	return i
}

// Wraps a loop's or an `else if`'s condition, so its line is reported each time it is checked.
wrap_cond :: proc(cond: ^ast.Expr, line: int) {
	add(cond.pos.offset, fmt.tprintf("__worlds_cond(%d) && (", line))
	add(cond.end.offset, ")")
}

// The `do` before a one-statement body, which becomes `{` when calls are added after the statement.
do_offset :: proc(body: ^ast.Block_Stmt) -> int {
	i := body.pos.offset
	for i > 0 && (source[i - 1] == ' ' || source[i - 1] == '\t') {
		i -= 1
	}
	if i >= 2 && source[i - 2:i] == "do" {
		return i - 2
	}
	return -1
}

// Adds calls at the start of a loop's body (the loop's variables), and after a `do` body's statement.
body :: proc(stmt: ^ast.Stmt, first: []string) {
	b, ok := stmt.derived_stmt.(^ast.Block_Stmt)
	if !ok {
		return
	}
	if !b.uses_do {
		if len(first) > 0 {
			add(b.open.offset + 1, fmt.tprintf(" %s;", strings.join(first, "; ", context.temp_allocator)))
		}
		return
	}
	// The statement of a `do` body is on the line already reported, so it gets no line call.
	s := b.stmts[0]
	after := changes(s, s.pos.line)
	if len(first) == 0 && len(after) == 0 {
		return
	}
	offset := do_offset(b)
	if offset < 0 {
		return
	}
	text := strings.builder_make(context.temp_allocator)
	strings.write_string(&text, "{")
	for f in first {
		fmt.sbprintf(&text, " %s;", f)
	}
	add(offset, strings.to_string(text), 2)
	tail := strings.builder_make(context.temp_allocator)
	for a in after {
		fmt.sbprintf(&tail, "; %s", a)
	}
	strings.write_string(&tail, " }")
	add(s.end.offset, strings.to_string(tail))
}

// The variables a loop sets on each pass.
loop_vars :: proc(s: ^ast.Stmt, line: int) -> [dynamic]string {
	list: [dynamic]string
	#partial switch v in s.derived_stmt {
	case ^ast.Range_Stmt:
		for e in v.vals {
			append_report(&list, line, e)
		}
	case ^ast.Unroll_Range_Stmt:
		if v.val0 != nil {
			append_report(&list, line, v.val0)
		}
		if v.val1 != nil {
			append_report(&list, line, v.val1)
		}
	case ^ast.For_Stmt:
		if v.init != nil {
			for c in changes(v.init, line) {
				append(&list, c)
			}
		}
		if v.post != nil {
			for c in changes(v.post, line) {
				found := false
				for existing in list {
					found ||= existing == c
				}
				if !found {
					append(&list, c)
				}
			}
		}
	}
	return list
}

stmts :: proc(list: []^ast.Stmt) {
	for s in list {
		line := s.pos.line
		#partial switch v in s.derived_stmt {
		case ^ast.Case_Clause:
			// A switch's cases are in its block's list, and aren't statements.
			continue
		case ^ast.Value_Decl:
			if !v.is_mutable {
				continue
			}
		case ^ast.Defer_Stmt:
			// The deferred statement reports its line when it runs, at the end of the procedure.
			if _, is_block := v.stmt.derived_stmt.(^ast.Block_Stmt); !is_block {
				inner := v.stmt
				text := strings.builder_make(context.temp_allocator)
				fmt.sbprintf(&text, "{{ __worlds_line(%d); ", inner.pos.line)
				add(inner.pos.offset, strings.to_string(text))
				tail := strings.builder_make(context.temp_allocator)
				for a in changes(inner, inner.pos.line) {
					fmt.sbprintf(&tail, "; %s", a)
				}
				strings.write_string(&tail, " }")
				add(inner.end.offset, strings.to_string(tail))
			}
			continue
		case ^ast.For_Stmt:
			body(v.body, loop_vars(s, line)[:])
			if v.cond != nil {
				// The condition reports the line, before the first pass and each pass after it.
				if calls_exit(s) {
					add(stmt_start(s), "__worlds_flush(); ")
				}
				wrap_cond(v.cond, line)
				continue
			}
		case ^ast.Range_Stmt, ^ast.Unroll_Range_Stmt:
			vars := loop_vars(s, line)
			#partial switch r in s.derived_stmt {
			case ^ast.Range_Stmt:
				body(r.body, vars[:])
			case ^ast.Unroll_Range_Stmt:
				body(r.body, vars[:])
			}
		case ^ast.If_Stmt:
			body(v.body, nil)
			for e := v.else_stmt; e != nil; {
				next, is_if := e.derived_stmt.(^ast.If_Stmt)
				if !is_if {
					body(e, nil)
					break
				}
				if next.cond != nil && next.cond.pos.line != line {
					wrap_cond(next.cond, next.cond.pos.line)
				}
				body(next.body, nil)
				e = next.else_stmt
			}
		case ^ast.When_Stmt:
			body(v.body, nil)
		}
		start := stmt_start(s)
		add(start, fmt.tprintf("__worlds_line(%d); ", line))
		if calls_exit(s) {
			add(start, "__worlds_flush(); ")
		}
		for a in changes(s, line) {
			add(s.end.offset, fmt.tprintf("; %s", a))
		}
	}
}

inside_proc: int

visit :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return v
	}
	#partial switch n in node.derived {
	case ^ast.Value_Decl:
		for value, i in n.values {
			if pl, ok := value.derived_expr.(^ast.Proc_Lit); ok && i < len(n.names) {
				name, _ := root(n.names[i])
				proc_names[pl] = name
			}
		}
	case ^ast.Proc_Lit:
		if b, ok := n.body.derived_stmt.(^ast.Block_Stmt); ok && !b.uses_do {
			line := n.pos.line
			text := strings.builder_make()
			fmt.sbprintf(&text, "__worlds_enter(%q, %d); defer __worlds_exit();", proc_names[n] or_else "proc", line)
			if n.type.params != nil {
				for field in n.type.params.list {
					for name in field.names {
						if call := report(line, name); call != "" {
							fmt.sbprintf(&text, " %s;", call)
						}
					}
				}
			}
			add(b.open.offset + 1, strings.to_string(text))
			inner := ast.Visitor{visit = visit_body}
			inside_proc += 1
			ast.walk(&inner, n.body)
			inside_proc -= 1
		}
		return nil
	}
	return v
}

visit_body :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil {
		return v
	}
	#partial switch n in node.derived {
	case ^ast.Value_Decl, ^ast.Proc_Lit:
		return visit(v, node)
	case ^ast.Block_Stmt:
		if !n.uses_do {
			stmts(n.stmts)
		}
	case ^ast.Case_Clause:
		stmts(n.body)
	}
	return v
}

// The column each edit starts at, for worlds_columns.odin.
line_and_column :: proc(offset: int) -> (line, column: int) {
	line = 1
	start := 0
	for i in 0 ..< offset {
		if source[i] == '\n' {
			line += 1
			start = i + 1
		}
	}
	return line, offset - start + 1
}

main :: proc() {
	if len(os.args) != 3 {
		fmt.eprintln("usage: worlds-rewrite <main.odin> <folder>")
		os.exit(2)
	}
	path, folder := os.args[1], os.args[2]
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintln("worlds-rewrite: can't read", path)
		os.exit(2)
	}
	source = string(data)
	file := ast.File {
		src      = source,
		fullpath = path,
	}
	p := parser.default_parser()
	if !parser.parse_file(&p, &file) || p.error_count > 0 {
		fmt.eprintln("worlds-rewrite: can't parse", path)
		os.exit(1)
	}
	for decl in file.decls {
		if imp, ok := decl.derived_stmt.(^ast.Import_Decl); ok {
			name := imp.name.text
			if name == "" {
				relpath := strings.trim(imp.relpath.text, "\"`")
				if colon := strings.last_index_byte(relpath, ':'); colon >= 0 {
					relpath = relpath[colon + 1:]
				}
				if slash := strings.last_index_byte(relpath, '/'); slash >= 0 {
					relpath = relpath[slash + 1:]
				}
				name = relpath
			}
			packages[name] = true
		}
	}
	v := ast.Visitor{visit = visit}
	for decl in file.decls {
		ast.walk(&v, decl)
	}
	slice.sort_by(edits[:], proc(a, b: Edit) -> bool {
		return a.offset < b.offset || (a.offset == b.offset && a.order < b.order)
	})

	out := strings.builder_make()
	columns := strings.builder_make()
	strings.write_string(&columns, "package main\n\n// Made by bin/worlds-rewrite: the text added to each line of main.odin, as line, column and length.\n__worlds_inserted := []__Worlds_Inserted{\n")
	last := 0
	for e in edits {
		strings.write_string(&out, source[last:e.offset])
		strings.write_string(&out, e.text)
		last = e.offset + e.remove
		line, column := line_and_column(e.offset)
		fmt.sbprintf(&columns, "\t{{%d, %d, %d}},\n", line, column, len(e.text) - e.remove)
	}
	strings.write_string(&out, source[last:])
	strings.write_string(&columns, "}\n")

	main_path := fmt.tprintf("%s/main.odin", folder)
	columns_path := fmt.tprintf("%s/worlds_columns.odin", folder)
	if os.write_entire_file(main_path, transmute([]u8)strings.to_string(out)) != nil ||
	   os.write_entire_file(columns_path, transmute([]u8)strings.to_string(columns)) != nil {
		fmt.eprintln("worlds-rewrite: can't write to", folder)
		os.exit(2)
	}
}
