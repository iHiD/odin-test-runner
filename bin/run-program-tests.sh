#!/usr/bin/env bash

# Synopsis:
# Test bin/build-program.sh and bin/run-program.sh by building the programs in
# program-tests/ and running them with a stand-in for the caller on the other
# end of the two named pipes.

# Output:
# Outputs what differs from the expected calls, output and exit codes.

# Example:
# ./bin/run-program-tests.sh

exit_code=0
work_dir=$(mktemp -d)

# Copies a program's folder to a place the build can write to, and builds it.
# $1: program folder
build_program() {
    program_dir=$(mktemp -d "${work_dir}/program.XXXXXX")
    cp -r "$1/." "${program_dir}"
    # The build's events go to a file, which is read as the calls pipe would be.
    INTEROP_CALLS="${work_dir}/build-events" bin/build-program.sh "${program_dir}" > "${work_dir}/build-output" 2>&1
    build_exit_code=$?
}

# Runs the built program, records each line it sends, and answers each one with the given reply.
# $1: reply to each call
run_program() {
    pipes_dir=$(mktemp -d "${work_dir}/pipes.XXXXXX")
    mkfifo "${pipes_dir}/calls" "${pipes_dir}/replies"
    : > "${work_dir}/received"

    INTEROP_CALLS="${pipes_dir}/calls" INTEROP_REPLIES="${pipes_dir}/replies" \
        bin/run-program.sh "${program_dir}" > "${work_dir}/output" 2>&1 &
    program=$!

    # A program that never opens the pipes would leave these opens waiting, so they run in the background.
    # The replies pipe is opened for reading too, so its open doesn't wait for the program.
    (
        exec 3< "${pipes_dir}/calls" 4<> "${pipes_dir}/replies"
        while IFS= read -r call <&3; do
            echo "${call}" >> "${work_dir}/received"
            case "${call}" in @*) continue ;; esac
            case "${call}" in
                program_started*) printf 'ok\n' >&4 ;;
                *) printf '%b\n' "$1" >&4 ;;
            esac
        done
    ) &
    caller=$!

    wait "${program}"
    program_exit_code=$?
    # The caller reads to the end of the calls pipe, which comes once the program has exited.
    wait "${caller}"
}

check() {
    if [ "$2" != "$3" ]; then
        echo "$1: expected '$3', got '$2'"
        exit_code=1
    fi
}

echo "maze: one build, then three runs of it"
build_program program-tests/maze
check "maze: build exit code" "${build_exit_code}" 0
check "maze: build output" "$(cat "${work_dir}/build-output")" ""
# The runs below would fail if they built the program again.
rm "${program_dir}/main.odin"

echo "maze: comparing the calls to expected_calls.txt"
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/maze/expected_calls.txt || exit_code=1
check "maze: exit code" "${program_exit_code}" 0
check "maze: output" "$(cat "${work_dir}/output")" ""

echo "maze: a failed call stops the program"
run_program 'error\tYou walked into a wall'
check "maze, failed call: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.executed_lines programs.stdout_per_line programs.structured_errors,program_started 0,@line_started 7,move 7,"
check "maze, failed call: exit code" "${program_exit_code}" 1

echo "maze: a done reply ends the program"
run_program 'done'
check "maze, done: calls" "$(tr '\n\t' ', ' < "${work_dir}/received")" "@launched tests.results_per_test tests.task_ids programs.stdout programs.executed_lines programs.stdout_per_line programs.structured_errors,program_started 0,@line_started 7,move 7,"
check "maze, done: exit code" "${program_exit_code}" 0

echo "lines: each line that runs, and each variable it changes"
build_program program-tests/lines
check "lines: build exit code" "${build_exit_code}" 0
run_program 'ok\ttrue'
lines=$(wc -l < program-tests/lines/expected_start.txt)
head -n "${lines}" "${work_dir}/received" | diff - program-tests/lines/expected_start.txt || exit_code=1
check "lines: the last event" "$(tail -n 1 "${work_dir}/received")" "$(printf '@lines_stopped\t17')"
check "lines: lines sent" "$(grep -c '^@line_started' "${work_dir}/received")" 10000
check "lines: exit code" "${program_exit_code}" 0

echo "prints: each print is sent with the line that printed it"
build_program program-tests/prints
check "prints: build exit code" "${build_exit_code}" 0
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/prints/expected_calls.txt || exit_code=1
check "prints: output" "$(cat "${work_dir}/output")" ""

echo "warning: the compiler's warning names the student's own line and column, and the traced copy still runs"
build_program program-tests/warning
check "warning: build exit code" "${build_exit_code}" 0
grep -q -F "/main.odin(9:2) Warning: step is deprecated" "${work_dir}/build-output" || {
    echo "warning: the build's output has no warning for line 9, column 2"
    cat "${work_dir}/build-output"
    exit_code=1
}
if grep -q -F ".worlds-trace" "${work_dir}/build-output"; then
    echo "warning: the build's output describes the traced copy"
    exit_code=1
fi
run_program 'ok\ttrue'
head -n 1 "${work_dir}/received" | grep -q -F "$(printf '\tprograms.executed_lines')" || {
    echo "warning: @launched doesn't announce executed lines"
    exit_code=1
}
grep -q -F "$(printf '@line_started\t9')" "${work_dir}/received" || {
    echo "warning: the program sent no @line_started for line 9"
    exit_code=1
}

echo "untraced: a program whose traced copy doesn't build runs as it is"
build_program program-tests/untraced
check "untraced: build exit code" "${build_exit_code}" 0
run_program 'ok'
check "untraced: features" "$(head -n 1 "${work_dir}/received")" "$(printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.structured_errors')"
check "untraced: output" "$(cat "${work_dir}/output")" "plain"

echo "does-not-compile: the compiler's error and exit code come back from the build"
build_program program-tests/does-not-compile
check "does-not-compile: build exit code" "${build_exit_code}" 1
grep -q -F "main.odin(4:" "${work_dir}/build-output" || {
    echo "does-not-compile: the build's output has no compile error for line 4"
    cat "${work_dir}/build-output"
    exit_code=1
}

if grep -q -F ".worlds-trace" "${work_dir}/build-output"; then
    echo "does-not-compile: the build's output describes the traced copy"
    exit_code=1
fi

echo "does-not-compile: the compile error is sent as an event"
check "does-not-compile: event" "$(grep '^@error_raised' "${work_dir}/build-events")" \
    "$(printf '@error_raised\tcompile\t4\t\tCannot convert '"'"'\"two\"'"'"' to '"'"'int'"'"' from '"'"'untyped string'"'"', got \"two\"\tfile\tmain.odin\tstart_column\t15\tend_column\t20\traw\tmain.odin(4:15) Error: Cannot convert '"'"'\"two\"'"'"' to '"'"'int'"'"' from '"'"'untyped string'"'"', got \"two\"')"

echo "does-not-compile: a program that wasn't built doesn't run"
run_program 'ok'
check "does-not-compile: exit code" "${program_exit_code}" 1
grep -q "Run bin/build-program.sh first" "${work_dir}/output" || {
    echo "does-not-compile: the output doesn't say that the program wasn't built"
    exit_code=1
}

echo "syntax-error: only the first syntax error is sent"
build_program program-tests/syntax-error
check "syntax-error: build exit code" "${build_exit_code}" 1
check "syntax-error: events" "$(grep '^@error_raised' "${work_dir}/build-events")" \
    "$(printf '@error_raised\tsyntax\t8\t\tExpected an operand\tfile\tmain.odin\tstart_column\t1\traw\tmain.odin(8:1) Syntax Error: Expected an operand')"

echo "runtime-error: the error is sent with its line, type and message"
build_program program-tests/runtime-error
check "runtime-error: build exit code" "${build_exit_code}" 0
run_program 'ok\ttrue'
diff "${work_dir}/received" program-tests/runtime-error/expected_calls_traced.txt || exit_code=1
grep -q -F "Index 7 is out of range 0..<3" "${work_dir}/output" || {
    echo "runtime-error: the runtime's message isn't in the error output"
    exit_code=1
}

echo "runtime-error: error output still arrives when the caller ends the program"
run_program 'done'
check "runtime-error, done: output" "$(cat "${work_dir}/output")" "about to move"
check "runtime-error, done: exit code" "${program_exit_code}" 0

rm -r "${work_dir}"
exit ${exit_code}
