#!/usr/bin/env bash
# Check that the examples can be compiled by `juliac --trim`: TriangleDemo,
# which uses what every application does, and Gallery, which uses every widget.
#
#   test/static/check.sh                  both checks, both examples
#   test/static/check.sh jet              JET only (~40 s an example): dynamic
#                                         dispatch and boxed variables in
#                                         FrontPane and the example
#   test/static/check.sh trim             juliac --trim=safe only (~40 s an
#                                         example, more when FrontPane has to
#                                         be precompiled for it first)
#   test/static/check.sh trim Gallery     one example only
#
# JET only reports what is in FrontPane and the example, so it misses a
# dynamic dispatch that code of theirs causes inside Base (a function handed
# to `findfirst` over a tuple, a vector shown with `print`); the trimmed build
# finds those too.
#
# JET comes from the test environment (test/Project.toml); juliac from PATH or
# ~/.julia/bin (`pkg> app add JuliaC`). A trimmed build is made from a copy of
# the example in a temporary directory, which is kept, and printed, only if
# TRIM_DIR is set: TRIM_DIR=/some/dir test/static/check.sh trim
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
checks=()
examples=()
for argument in "$@"; do
    case $argument in
        jet|trim) checks+=("$argument") ;;
        *)
            [ -f "$root/examples/$argument/Project.toml" ] ||
                { echo "unknown check or example: $argument (jet, trim, or a directory of examples/)"; exit 2; }
            examples+=("$argument") ;;
    esac
done
[ ${#checks[@]} -gt 0 ] || checks=(jet trim)
[ ${#examples[@]} -gt 0 ] || examples=(TriangleDemo Gallery)

# Versions to pin in the copy for the trimmed build, until they compile trimmed.
# Bzip2_jll 1.0.10 (LazyJLLWrappers) reads an untyped global in `__init__`.
pins=("Bzip2_jll@1.0.9")

status=0

run_jet() {
    local example=$1
    echo "=== JET: @report_opt $example.main"
    if JULIA_LOAD_PATH="@:$root/test:@stdlib" julia --project="$root/examples/$example" \
            "$root/test/static/jet.jl" "$example"; then
        echo "=== JET: $example passed"
    else
        echo "=== JET: $example FAILED"; status=1
    fi
}

run_trim() {
    local example=$1
    echo "=== trim: juliac --trim=safe examples/$example"
    local juliac
    juliac=$(command -v juliac || echo "$HOME/.julia/bin/juliac")
    [ -x "$juliac" ] || { echo "juliac not found; install it with \`pkg> app add JuliaC\`"; status=1; return; }
    local dir=${TRIM_DIR:-$(mktemp -d)}
    # TriangleDemo is built as triangle_demo.
    local program
    program=$(echo "$example" | sed -E 's/([a-z0-9])([A-Z])/\1_\2/g' | tr '[:upper:]' '[:lower:]')
    mkdir -p "$dir"
    rm -rf "$dir/$example" "$dir/build-$program"
    cp -r "$root/examples/$example" "$dir/$example"
    # The copy is outside the workspace: build it with this checkout of
    # FrontPane, not the one its [sources] fetches for `pkg> app add`.
    rm -rf "$dir/$example/test" "$dir/$example/Manifest.toml"
    sed -i "s|^FrontPane = {.*}|FrontPane = {path = \"$root\"}|" "$dir/$example/Project.toml"
    if [ ${#pins[@]} -gt 0 ]; then
        julia --project="$dir/$example" -e '
            using Pkg
            for pin in ARGS
                name, version = String.(split(pin, "@"))
                Pkg.add(; name, version, preserve = Pkg.PRESERVE_ALL, io = devnull)
                Pkg.pin(name; io = devnull)
            end' "${pins[@]}"
    fi
    if (cd "$dir" && "$juliac" --output-exe "$program" --bundle "$dir/build-$program" \
            --trim=safe --experimental "$dir/$example"); then
        echo "=== trim: $example passed${TRIM_DIR:+, $dir/build-$program/bin/$program}"
    else
        echo "=== trim: $example FAILED"; status=1
    fi
    [ -n "${TRIM_DIR:-}" ] || rm -rf "$dir"
}

for check in "${checks[@]}"; do
    for example in "${examples[@]}"; do
        "run_$check" "$example"
    done
done
exit $status
