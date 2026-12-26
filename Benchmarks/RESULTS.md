# DiskTide · measurements

## Recorded timings

One Apple Silicon Mac, macOS 27.2, Swift 6.4. Optimized command-line scanners, three runs per version. Values are median seconds (min–max). The OS cache was shared and other sessions were active.

| Workload | Original | Current |
| --- | ---: | ---: |
| Live `~/Developer`, 1,382,092–1,382,144 entries | 31.48 (31.15–31.68) | 14.81 (14.68–22.20) |
| Xcode.app, 166,835 | 1.672 (1.398–3.916) | 0.973 (0.919–1.052) |
| System Frameworks, 42,512 | 0.424 (0.414–0.959) | 0.357 (0.346–0.358) |
| Generated in memory, 965,000 | 0.411 (0.377–0.413) | 0.460 (0.432–0.473) |
| Generated in memory, 9,650,000 | Old cap | 3.006 (2.997–3.010) |

Developer took **53% less time** at the median. Median peak scanner RSS fell from 493 to 307 MiB. The current version supplied the first provisional ranking in 0.101–0.103 s. The original supplied item sizes at completion. These timings exclude UI rendering. Both byte totals matched across versions on Xcode and Frameworks. Developer changed between runs. Generated tests exclude disk I/O. DaisyDisk was unavailable.

## Startup Data coverage

One run of `/System/Volumes/Data` visited **8,905,045 entries in 131.25 s**, peaking at 612.5 MiB RSS. The traversal finished with **partial coverage**. Of 872 gaps, 679 reported “Operation not permitted”, 164 “Permission denied” and 29 cloud-only folders stayed offline. The sealed System volume and other mounts were outside scope. App permissions can differ from the command line.

Measured regular files totaled **2,802,046,124,032 allocated bytes** (filesystem-attributed blocks × 512) and **2,986,824,853,785 logical bytes** (file lengths including sparse holes). Hard links count once per device and inode. Symlinks are skipped. APFS clones can share blocks across distinct files, so summed allocation can exceed drive capacity. Snapshots can retain blocks. Shared container space, metadata and purgeable storage also affect free space. Neither total predicts reclaimable space.

## Verification and limits

- All 23 core tests and both launch checks passed. A separate volume pass matched both measures against individual no-follow stats for 30,558 names, including 3,444 large files. Finder handoff used a recording substitute. Live Finder selection and physical clone or snapshot behavior remain untested.
- The 1.5M cutoff is gone. Memory budgets grouped 7,365,725 Data entries while retaining their measured totals. Scanning a smaller folder for names replaces the current result. Identity-index exhaustion stops with partial totals. Depth is limited to 512 levels. Blocked filesystem calls can delay cancellation.

[Raw measurements](samples.tsv) · [Method](METHOD.md) · [Run guide](../README.md)
