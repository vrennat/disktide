#!/bin/sh
set -eu
cd "$(dirname "$0")"
. Scripts/environment.sh
case "${1-}" in
    build)
        compile -O -D BASELINE Benchmarks/Original/*.swift Benchmarks/Run.swift -o "$build/before"
        compile -O Sources/Directory.swift Sources/Bulk.swift Sources/Prefetch.swift Sources/Model.swift Sources/Storage.swift Sources/Scanner.swift Benchmarks/Run.swift -o "$build/after"
        ;;
    before|after)
        binary=$1; shift
        "$build/$binary" "$@"
        check_space
        ;;
    *) echo "Use build, before or after" >&2; exit 2;;
esac
