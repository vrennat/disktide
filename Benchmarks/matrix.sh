#!/bin/sh
# Run after ./bench.sh build. One scanner in the foreground at a time.
set -eu
cd "$(dirname "$0")/.."
. Scripts/environment.sh
dest=$(mktemp -d "$build/runs.XXXXXXXX")
echo "$dest"
for fixture in /Applications/Xcode.app /System/Library/Frameworks "$HOME/Developer"; do
    if [ -d "$fixture" ]; then
        ./Benchmarks/repeat.sh "$fixture" > "$dest/$(basename "$fixture").txt"
    fi
done
./Benchmarks/repeat.sh --synthetic 5000 192 > "$dest/synthetic.txt"
for n in 1 2 3; do
    ./bench.sh after --synthetic 50000 192 >> "$dest/scale.txt"
done
wc -l "$dest"/*.txt
