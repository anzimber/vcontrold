#!/bin/sh
set -eu

project_dir=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
build_dir=${1:-"$project_dir/build-quality"}

llvm_version=${LLVM_VERSION:-18}
case "$llvm_version" in
    ''|*[!0-9]*) echo "Invalid LLVM_VERSION: $llvm_version" >&2; exit 2 ;;
esac
clang="clang-$llvm_version"
clang_tidy="clang-tidy-$llvm_version"
run_tidy="run-clang-tidy-$llvm_version"
scan="scan-build-$llvm_version"

for program in "$clang" "$clang_tidy" "$run_tidy" "$scan" cppcheck valgrind; do
    if ! command -v "$program" >/dev/null 2>&1; then
        echo "Missing required program: $program" >&2
        exit 2
    fi
done

cmake -S "$project_dir" -B "$build_dir" \
    -DCMAKE_C_COMPILER="$(command -v "$clang")" \
    -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
    -DCMAKE_BUILD_TYPE=Debug \
    -DMANPAGES=OFF \
    -DVSIM=ON \
    -DBUILD_TESTING=ON
cmake --build "$build_dir" --parallel
ctest --test-dir "$build_dir" --output-on-failure

cppcheck \
    --project="$build_dir/compile_commands.json" \
    --enable=warning,performance,portability \
    --check-level=exhaustive \
    --inline-suppr \
    --suppress=missingIncludeSystem \
    --error-exitcode=2 \
    --quiet

"$run_tidy" \
    -clang-tidy-binary "$(command -v "$clang_tidy")" \
    -p "$build_dir" \
    -config-file="$project_dir/.clang-tidy" \
    -header-filter="^$project_dir/src/" \
    "$project_dir/src"

scan_dir="$build_dir/scan-build"
"$scan" --use-analyzer "$(command -v "$clang")" --status-bugs cmake \
    -S "$project_dir" -B "$scan_dir" \
    -DCMAKE_C_COMPILER="$(command -v "$clang")" \
    -DCMAKE_BUILD_TYPE=Debug \
    -DMANPAGES=OFF \
    -DVSIM=ON \
    -DBUILD_TESTING=ON
"$scan" --use-analyzer "$(command -v "$clang")" --status-bugs cmake --build "$scan_dir" --clean-first --parallel

# Valgrind 3.22 cannot initialize its private descriptors with the unusually
# large soft descriptor limit used by some containers and CI runners.
# Linux is the supported environment for this quality script.
# shellcheck disable=SC3045
ulimit -n 1024

for test_binary in \
    test_common test_client test_parser test_framer test_arithmetic test_cycle_time
do
    valgrind \
        --quiet \
        --leak-check=full \
        --show-leak-kinds=definite \
        --errors-for-leak-kinds=definite \
        --error-exitcode=99 \
        "$build_dir/$test_binary"
done
