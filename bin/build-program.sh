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

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\ttests.task_ids\tprograms.stdout\tprograms.executed_lines\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(dirname "$(dirname "$(realpath "${BASH_SOURCE[0]}")")")

cd "$1" || exit 1

# The folder is one package, and the build also compiles the packages in it that the program imports.
# -use-single-module builds one LLVM module for the whole program, as bin/run.sh does.
# The plain program is built first, so compile errors describe the student's own code.
odin build . -out:program -use-single-module || exit $?

# The rewriter is built at image build. A checkout used outside the image
# builds it the first time it is needed.
rewrite="${runner_dir}/bin/worlds-rewrite"
if [ ! -x "${rewrite}" ]; then
    odin build "${runner_dir}/program/rewriter" -out:"${rewrite}" > /dev/null 2>&1
fi

# Build a copy of the folder, with calls to the line tracer added to main.odin
# and the tracer added to the package. The copy's compile errors stay out of the
# output, because they could describe the added calls. If the copy doesn't
# build, the plain program is kept, and bin/run-program.sh doesn't announce
# executed lines or stdout per line.
trace_dir=.worlds-trace
if [ -e "${trace_dir}" ]; then
    rm -r "${trace_dir}"
fi
mkdir "${trace_dir}" || exit 1
for entry in *; do
    [ "${entry}" = program ] || cp -R "${entry}" "${trace_dir}/"
done
if "${rewrite}" main.odin "${trace_dir}" 2>> "${trace_dir}/errors" \
    && cp "${runner_dir}/program/worlds_trace.odin" "${runner_dir}/program/worlds_stdout.odin" "${trace_dir}/" \
    && (cd "${trace_dir}" && odin build . -out:program -use-single-module >> errors 2>&1); then
    mv "${trace_dir}/program" program
    touch "${trace_dir}/built"
fi
exit 0
