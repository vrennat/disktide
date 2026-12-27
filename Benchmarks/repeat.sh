#!/bin/sh
# Run after ./bench.sh build. One process per observation, no cache flush.
set -eu
cd "$(dirname "$0")/.."
. Scripts/environment.sh
for n in 1 2 3; do
    check_space
    printf '%s ' "$n"
    "$build/bench" "$@"
done
