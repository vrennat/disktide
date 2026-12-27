#!/bin/sh
set -eu
cd "$(dirname "$0")"
. Scripts/environment.sh
case "${1-}" in
    build)
        compile -O Sources/Directory.swift Sources/Bulk.swift Sources/Prefetch.swift Sources/Model.swift Sources/Storage.swift Sources/Scanner.swift Benchmarks/Run.swift -o "$build/bench"
        ;;
    run)
        shift
        "$build/bench" "$@"
        check_space
        ;;
    *) echo "Use build or run" >&2; exit 2;;
esac
