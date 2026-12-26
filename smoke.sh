#!/bin/sh
set -eu
cd "$(dirname "$0")"
. Scripts/environment.sh
codesign --verify --verbose=2 "DiskTide Next.app"
"DiskTide Next.app/Contents/MacOS/DiskTide" --smoke-test
# Let Launch Services create both streams, inside an isolated directory.
logs=$(mktemp -d "$build/tmp/launch.XXXXXXXX")
open -W -n -g -j --stdout "$logs/out" --stderr "$logs/err" "$PWD/DiskTide Next.app" --args --smoke-test
grep -q "PASS: AppKit launch" "$logs/out"
echo "PASS: Launch Services"
unlink "$logs/out"
unlink "$logs/err"
rmdir "$logs"
check_space
