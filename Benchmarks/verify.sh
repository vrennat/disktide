#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
. Scripts/environment.sh
compile -O Sources/Directory.swift Sources/Bulk.swift Sources/Prefetch.swift Sources/Model.swift \
 Sources/Storage.swift Sources/Scanner.swift Benchmarks/Verify.swift -o "$build/verify"
"$build/verify" "$@"
check_space
