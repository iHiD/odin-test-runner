#!/usr/bin/env bash

# Synopsis:
# Run the program in a folder once, after bin/build-program.sh has built it.

# Arguments:
# $1: path to the folder that holds the program

# Environment:
# INTEROP_CALLS and INTEROP_REPLIES are the paths of two named pipes, set by the caller.
# The program inherits them, and its library uses them to talk to the caller.

# Output:
# The program's output, error output and exit code.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
    exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    features='tests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.executed_lines\tprograms.stdout_per_line\tprograms.structured_errors'
    # bin/build-program.sh leaves the plain program when the traced copy doesn't build.
    [ -e "$1/.worlds-trace/built" ] || features=${features/\\tprograms.executed_lines\\tprograms.stdout_per_line/}
    printf "@launched\t${features}\n" >&9
fi

cd "$1" || exit 1

if [ ! -x program ]; then
    echo "$1 has no built program. Run bin/build-program.sh first." >&2
    exit 1
fi

# The program's error output goes to a file, so program/worlds_errors.odin can read
# the runtime's message when the program crashes. The file is copied to error
# output when the program has ended, however it ended.
WORLDS_STDERR=$(mktemp) || exit 1
export WORLDS_STDERR
# When the caller stops a program that runs too long, this script waits for it to end, and then copies its error output.
# The waits' error output is dropped, so Bash doesn't add its own message when the program crashes.
trap true TERM
./program 0<&0 2>> "${WORLDS_STDERR}" &
program=$!
wait "${program}" 2> /dev/null
exit_code=$?
# A stop request ends the wait at once, and the program has had the same request.
while kill -0 "${program}" 2> /dev/null; do
    wait "${program}" 2> /dev/null
    exit_code=$?
done
sed 's#/\.worlds-trace/main\.odin(#/main.odin(#g' "${WORLDS_STDERR}" >&2
rm "${WORLDS_STDERR}"
exit "${exit_code}"
