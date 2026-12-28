# Turns the JSON that `odin check -json-errors` writes into @error_raised events, one a line.
# $dir is the program's folder with a slash at the end, so each file is named from there.
#
# Odin marks a syntax error as a warning whose message starts "Syntax Error: ", and reports only
# syntax errors when a file has any. Only the first is sent, because the rest follow from it.
# Other warnings are skipped.

def escape: tostring | gsub("\\\\"; "\\\\") | gsub("\t"; "\\t") | gsub("\n"; "\\n") | gsub("\r"; "\\r");

[.errors[] | select(.type == "warning" and (.msgs[0] | startswith("Syntax Error: ")))] as $syntax
| (if ($syntax | length) > 0 then [$syntax[0]] else [.errors[] | select(.type == "error")] end)[]
| (.msgs[0] | startswith("Syntax Error: ")) as $is_syntax
| (.pos.file | ltrimstr($dir)) as $file
| [
    "@error_raised",
    (if $is_syntax then "syntax" else "compile" end),
    .pos.line,
    "",
    (if $is_syntax then .msgs[0][14:] else .msgs[0] end),
    "file", $file
  ]
  + (if .pos.column > 0 then ["start_column", .pos.column] else [] end)
  + (if .pos.end_column > .pos.column then ["end_column", .pos.end_column] else [] end)
  + ["raw", "\($file)(\(.pos.line):\(.pos.column)) \(if $is_syntax then "" else "Error: " end)\(.msgs | map(ltrimstr("\t")) | join("\n"))"]
| map(escape) | join("\t")
