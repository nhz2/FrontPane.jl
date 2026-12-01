#!/usr/bin/env bash
# Check that the TriangleDemo example can be compiled by `juliac --trim`.
#
#   test/static/check.sh          both checks
#   test/static/check.sh jet      JET only (~40 s): dynamic dispatch and boxed
#                                 variables in FrontPane and TriangleDemo
#   test/static/check.sh trim     juliac --trim=safe only (a few minutes)
#
# JET comes from the test environment (test/Project.toml); juliac from PATH or
# ~/.julia/bin (`pkg> app add JuliaC`). The trimmed build is made from a copy of
# examples/TriangleDemo in a temporary directory, which is kept, and printed,
# only if TRIM_DIR is set: TRIM_DIR=/some/dir test/static/check.sh trim
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
demo=$root/examples/TriangleDemo
checks=("$@")
[ $# -gt 0 ] || checks=(jet trim)

# Versions to pin in the copy for the trimmed build, until they compile trimmed.
# Bzip2_jll 1.0.10 (LazyJLLWrappers) reads an untyped global in `__init__`.
pins=("Bzip2_jll@1.0.9")

status=0

run_jet() {
    echo "=== JET: @report_opt TriangleDemo.main"
    if JULIA_LOAD_PATH="@:$root/test:@stdlib" julia --project="$demo" "$root/test/static/jet.jl"; then
        echo "=== JET: passed"
    else
        echo "=== JET: FAILED"; status=1
    fi
}

run_trim() {
    echo "=== trim: juliac --trim=safe examples/TriangleDemo"
    local juliac
    juliac=$(command -v juliac || echo "$HOME/.julia/bin/juliac")
    [ -x "$juliac" ] || { echo "juliac not found; install it with \`pkg> app add JuliaC\`"; status=1; return; }
    local dir=${TRIM_DIR:-$(mktemp -d)}
    mkdir -p "$dir"
    rm -rf "$dir/TriangleDemo" "$dir/build"
    cp -r "$demo" "$dir/TriangleDemo"
    # The copy finds FrontPane at its real path, not at ../..
    sed -i "s|path = \"../..\"|path = \"$root\"|" "$dir/TriangleDemo/Project.toml" "$dir/TriangleDemo/Manifest.toml"
    if [ ${#pins[@]} -gt 0 ]; then
        julia --project="$dir/TriangleDemo" -e '
            using Pkg
            for pin in ARGS
                name, version = String.(split(pin, "@"))
                Pkg.add(; name, version, preserve = Pkg.PRESERVE_ALL, io = devnull)
                Pkg.pin(name; io = devnull)
            end' "${pins[@]}"
    fi
    if (cd "$dir" && "$juliac" --output-exe triangle_demo --bundle "$dir/build" \
            --trim=safe --experimental "$dir/TriangleDemo"); then
        echo "=== trim: passed${TRIM_DIR:+, $dir/build/bin/triangle_demo}"
    else
        echo "=== trim: FAILED"; status=1
    fi
    [ -n "${TRIM_DIR:-}" ] || rm -rf "$dir"
}

for check in "${checks[@]}"; do
    case $check in
        jet) run_jet ;;
        trim) run_trim ;;
        *) echo "unknown check: $check (jet or trim)"; exit 2 ;;
    esac
done
exit $status
