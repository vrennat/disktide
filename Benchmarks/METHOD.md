# Reproducing the scanner measurements

The harness compiles the scanner as a Swift 6 executable with the app's optimization and deployment flags. The command-line driver in `Run.swift` retains the result through measurement. No GUI is running inside the measured process.

From the DiskTide project directory, run the following commands with the existing Apple toolchain.

```sh
./bench.sh build
./Benchmarks/matrix.sh
```

The matrix prints its new local results directory. Each workload launches three processes sequentially. Separate processes isolate high-water memory counters. The OS cache is shared. There is no cache purge or attempt to simulate a cold boot. Do not assume nominally identical directories remain unchanged between passes. Compare entry and skip counts and both byte totals in the raw logs first.

The recorded results also compare the original scanner, compiled with the same flags. Each paired workload ran in the order **original, current, current, original, original, current**. In `samples.tsv` these are `before` and `after`. The original's sources and the paired harness were removed after version 1.3.0. Check out the `v1.3.0` tag to repeat the comparison.

To run one workload or the startup Data volume explicitly, use any of these commands.

```sh
./Benchmarks/repeat.sh /Applications/Xcode.app
./Benchmarks/repeat.sh "$HOME/Developer"
./Benchmarks/repeat.sh --synthetic 5000 192
./bench.sh run --synthetic 50000 192
/usr/bin/time -l ./bench.sh run /System/Volumes/Data
./Benchmarks/verify.sh /System/Volumes/Data
```

The driver uses a monotonic clock around traversal, aggregation and ordering. It checks that root totals equal the two independent running sums. `cpu` includes process user and system time. `rssMiB` is macOS `getrusage(RUSAGE_SELF).ru_maxrss` divided by 1,048,576. It includes the scanner process and runtime and excludes the separate running GUI. The wrapper around the Data scan adds shell and measurement overhead, so use the driver's own `wall` and `rssMiB` for comparisons.

`tick` is the first nonempty progress callback. `ranked` is the first callback carrying a positive-sized root entry for the live ranking. The original engine exposed a running byte count but no per-entry results until return, so its ranked time is the full traversal time. This is a measurement of data availability, not time to painted pixels or a finished, interactive chart. The driver does not create a file per scanned row.

## Workloads

- The installed Xcode application and System Frameworks tree exercise real APFS reads, shallow and deep directories, symlinks, protected system files, and hard links. Neither fixture is copied or changed.
- The live Developer tree reflects working directories and package stores. It is not frozen. This run can differ from an earlier GUI run through cache state, background activity, root contents, QoS and process permissions.
- The generated tree isolates aggregation and indexing from filesystem latency. It emits one directory per group, then a chosen number of names lazily. Every sixteenth name reuses the preceding file’s inode. Names congruent to 1 modulo 64 are symbolic links. Other file names numbered `i` contribute `4096 × (i mod 17)` allocated bytes and `3011 × (i mod 31)` logical bytes. The large case uses 50,000 directories of 192 names. No large on-disk fixture is created.
- A startup Data scan covers entries with the selected device ID that the calling process can enumerate. It excludes the sealed System volume, mounted volumes and unavailable directories. CLI and app access may differ. The verification driver uses identical traversal, then compares metadata against a same-directory `fstatat` without following links. It includes every regular name with either measure at least 128 MiB and a deterministic sample of other inode IDs (high byte zero after 64-bit multiplicative mixing, about 1 in 256). It distinguishes changed identities and missing names from differing sizes. Sample sums are before link deduplication. It stores counts, never a file manifest.

## Profiling

The initial profile used the system `sample` utility on a separate scanner process, never on the displayed app. For a local repeat, use a long enough workload for the five-second sample. Sampling is separate from the recorded timings.

```sh
.build/bench "$HOME/Developer" &
scanner_pid=$!
sample "$scanner_pid" 5 5 -file .build/scanner-profile.txt
wait "$scanner_pid"
```
