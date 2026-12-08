#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
configuration=${SYMPHONY_ECF:-"$repo_root/symphony.ecf"}
target=symphony
project="$repo_root/.build/ubuntu/eiffel"
binary_name=symphony
mode=-freeze
code_dir=W_code
clean=()
for option in "$@"; do
    case "$option" in
        --clean) clean=(-clean) ;;
        --finalize) mode=-finalize; code_dir=F_code ;;
        --test)
            target=test_runner
            project="$repo_root/.build/ubuntu/eiffel-tests"
            binary_name=symphony_tests
            ;;
        *)
            echo "Usage: bash scripts/build.sh [--clean] [--finalize] [--test]" >&2
            exit 2
            ;;
    esac
done

compiler=ec
if ! command -v ec >/dev/null; then
    compiler="${ISE_EIFFEL:-}/studio/spec/${ISE_PLATFORM:-}/bin/ec"
    if [[ ! -x "$compiler" ]]; then
        echo "Cannot find ec. Set up EiffelStudio and add its platform bin directory to PATH." >&2
        exit 1
    fi
    export PATH="${compiler%/*}:$PATH"
fi

if ! version=$("$compiler" -version 2>&1); then
    printf 'Unable to run %s -version.\n%s\n' "$compiler" "$version" >&2
    exit 1
fi
printf '%s\n' "$version"
if [[ ! "$version" =~ ([0-9]+)\.([0-9]+) ]] ||
    (( 10#${BASH_REMATCH[1]} < 25 || (10#${BASH_REMATCH[1]} == 25 && 10#${BASH_REMATCH[2]} < 2) )); then
    echo "Symphony requires EiffelStudio 25.02 or newer." >&2
    exit 1
fi

mkdir -p -- "$project"
compiler_log=$(mktemp "$project/compile.XXXXXXXX.log")
trap 'rm -f -- "$compiler_log"' EXIT
"$compiler" -batch -config "$configuration" -target "$target" -project_path "$project" \
    "${clean[@]}" "$mode" -c_compile 2>&1 | tee "$compiler_log"
# Some ec versions return success after the generated C build fails.
if grep -Eiq 'fatal error:|C compilation failed|make(\[[0-9]+\])?: \*\*\*' "$compiler_log"; then
    echo "The native C build failed." >&2
    exit 1
fi

binary="$project/EIFGENs/$target/$code_dir/$binary_name"
if [[ ! -f "$binary" || ! -x "$binary" ]]; then
    echo "Compilation finished without producing $binary." >&2
    exit 1
fi
printf 'Built %s\n' "$binary"
if [[ "$target" == test_runner ]]; then
    cd -- "$repo_root"
    "$binary"
fi
