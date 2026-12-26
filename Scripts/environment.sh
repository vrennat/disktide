# Sourced from the project root. No package resolution or shared build cache.
set -eu
build="$PWD/.build"
check_space() {
    free=$(df -kP . | awk 'END{print $4}')
    used=$(du -sk "$build" | awk '{print $1}')
    if [ "$free" -lt 6291456 ] || [ "$used" -gt 524288 ]; then
        echo "Stopping. Need at least 6 GiB free and at most 512 MiB in .build. Available: ${free} KiB. Build: ${used} KiB." >&2
        exit 1
    fi
}
mkdir -p "$build"
check_space
mkdir -p "$build/tmp" "$build/modules"
export TMPDIR="$build/tmp/"
compile() {
    check_space
    xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx14.0" \
        -j 2 -whole-module-optimization -num-threads 1 -module-cache-path "$build/modules" "$@"
    check_space
}
