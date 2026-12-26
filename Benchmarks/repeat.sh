#!/bin/sh
# Run after ./bench.sh build. One process per observation, no cache flush.
set -eu
cd "$(dirname "$0")/.."
. Scripts/environment.sh
for which in before after after before before after; do
    check_space
    printf '%s ' "$which"
    "$build/$which" "$@"
done
