#!/usr/bin/env bash

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, a `main` package with main.odin as its entry file

# Output:
# The compiler's output, error output and exit code.
# The built program is left in the folder as `program`. If a traced copy of
# main.odin builds, `program` is the traced build, which sends @line_started and
# @variable_changed events (see program/rewriter and program/worlds_trace.odin),
# and sends each print as @stdout_written (see program/worlds_stdout.odin).
# If the program doesn't compile, each error is also sent on the calls pipe as
# @error_raised. program/worlds_errors.odin joins the program, and sends a
# run-time error on the calls pipe.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.executed_lines\tprograms.stdout_per_line\tprograms.structured_errors\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")

cd "$1" || exit 1

# The handler for run-time errors joins the folder's `main` package. It needs nothing from the folder.
cp "${runner_dir}/program/worlds_errors.odin" . || exit 1

# The rewriter is built at image build. A checkout used outside the image
# builds it the first time it is needed.
rewrite="${runner_dir}/bin/worlds-rewrite"
if [ ! -x "${rewrite}" ]; then
    odin build "${runner_dir}/program/rewriter" -out:"${rewrite}" > /dev/null 2>&1
fi

# The traced copy is built first: a folder with calls to the line tracer added
# to main.odin and the tracer added to the package. If it builds with no output,
# it is the program, and the plain program is never built. The copy's errors
# and warnings stay out of the output, because they describe the copy's columns
# and the added calls.
trace_dir=.worlds-trace
if [ -e "${trace_dir}" ]; then
    rm -r "${trace_dir}"
fi
mkdir "${trace_dir}" || exit 1
for entry in *; do
    [ "${entry}" = program ] || cp -R "${entry}" "${trace_dir}/"
done
traced=false
if "${rewrite}" main.odin "${trace_dir}" 2>> "${trace_dir}/errors" \
    && cp "${runner_dir}/program/worlds_trace.odin" "${runner_dir}/program/worlds_stdout.odin" "${trace_dir}/" \
    && (cd "${trace_dir}" && odin build . -out:program -use-single-module >> errors 2>&1); then
    traced=true
    if [ ! -s "${trace_dir}/errors" ]; then
        mv "${trace_dir}/program" program
        touch "${trace_dir}/built"
        exit 0
    fi
fi

# If the copy didn't build, or the compiler had something to say about it, the
# plain program is built, so the errors and warnings describe the student's own
# code. If the copy built, it is still the program, and if it didn't,
# bin/run-program.sh doesn't announce executed lines or stdout per line.
# The folder is one package, and the build also compiles the packages in it that the program imports.
# -use-single-module builds one LLVM module for the whole program, as bin/run.sh does.
odin build . -out:program -use-single-module
exit_code=$?

# A check with -json-errors gives the same errors as data. It runs only when the build has failed.
if [ "${exit_code}" -ne 0 ]; then
    if [ -n "${INTEROP_CALLS:-}" ]; then
        odin check . -json-errors 2>&1 > /dev/null \
            | jq -r --arg dir "$(pwd -P)/" -f "${runner_dir}/bin/compile-errors.jq" >> "${INTEROP_CALLS}"
    fi
    exit "${exit_code}"
fi
if [ "${traced}" = true ]; then
    mv "${trace_dir}/program" program
    touch "${trace_dir}/built"
fi
exit 0
