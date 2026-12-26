#!/bin/sh
set -eu
cd "$(dirname "$0")"
. Scripts/environment.sh
set --
for file in Sources/*.swift; do
    if [ "$file" != "Sources/Launch.swift" ]; then set -- "$@" "$file"; fi
done
compile "$@" Tests/Preview.swift -o "$build/Preview"
mkdir -p "$build/next-previews"
"$build/Preview" "$build/next-previews"
check_space
