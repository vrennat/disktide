# DiskTide

A native, read-only folder and volume explorer for macOS. It uses SwiftUI for the view, AppKit for the window, menus, chooser and Finder integration, and Darwin for filesystem metadata. It has no third-party dependencies.

## Run

Download the zip from [Releases](https://github.com/vrennat/disktide/releases), unzip it and move **DiskTide.app** to Applications. Releases are for Apple silicon and macOS 14 or later, signed and notarized.

Or build it with the Xcode toolchain. It was built and tested on Apple silicon with Apple Swift 6.4 and macOS 27.2.

```sh
git clone https://github.com/vrennat/disktide.git
cd disktide
./build.sh
open "DiskTide.app"
```

1. Click **Choose Folder or Volume…** (⌘O). In the chooser, ⇧⌘C shows the computer’s volumes. Select the folder or mounted volume and click **Scan**. **Scan Startup Data** (⌘D) measures the mounted startup Data volume at `/System/Volumes/Data`, including accessible users and applications. The sealed System volume, external disks and other mounts are separate scans.
2. Watch the five largest root entries measured so far, elapsed time, entry count, bytes, current name, skips and errors. The active branch is marked Scanning and grows as files are measured. Rankings are provisional until the scan ends. The number of entries is unknown at the start, so the spinner has no percentage. **Cancel Scan** (Escape) retains a partial result. macOS can present its own permission prompts. Denied access is reported and requires no change to system settings.
3. **Allocated** is the default. **Logical** changes the ordering, shares and chart immediately. The info button explains the two measures. **Scan Report** (⌘I) shows exact byte totals for the scanned root, counts of exclusions and any error paths. Select an error to visit the affected entry or summary row. Error counts include grouped entries. The report keeps the first example per displayed row.
4. The inner ring represents the current folder’s children. Each outer ring adds a level, up to four. Angle represents a share of the current folder. Color matches the first-level row. The light tracks beyond a file have no descendants. Slices below 0.12% are grouped in gray within their parent. The list retains individual entries, including zero-byte and excluded items, until the display budget is reached. Gray wedges for tiny slices are independent of that memory budget.
5. Hover over a slice or row to inspect it. Click a folder to drill in. Click a file to select it and see exact sizes. Choosing a nested file also opens its containing folder. Use the path buttons or Back (⌘[). A jump across several rings is one Back step. Escape clears a file selection.
6. Click a row’s magnifying glass to show that item in Finder. The folder button by the title reveals the current folder. ⌘J reveals the selection or current folder. ⌘R rescans the original selection. Paths can become stale if another program moves a file.

## Terminal mode

The same binary runs in a terminal with the same scanner and ring chart, and is just as read-only. It scans the current folder unless you name one.

```sh
disktide ~/Developer
```

Opening the app from Applications once sets up the `disktide` command. It links to the app from the first of `/opt/homebrew/bin`, `/usr/local/bin` and `~/.local/bin` that exists and is writable, and leaves any other file named `disktide` alone. If you have none of them, make the link yourself:

```sh
sudo mkdir -p /usr/local/bin
sudo ln -s /Applications/DiskTide.app/Contents/MacOS/DiskTide /usr/local/bin/disktide
```

Arrows or `hjkl` move, Return opens a folder or previews a file, Left goes back, `m` switches Allocated and Logical, `o` shows the selection in Finder, `r` rescans, `q` quits. Escape stops a scan and keeps the partial result. Hover over a slice or row to see its name, size and share without moving the selection. Click a folder to open it or a file to select it. Click the middle of the chart to go back. Terminal mode allows up to 2 GiB of row detail, against 288 MiB in the window app, so large home folders are not collapsed into Summarized entries. The chart is hidden below 72 columns. Hover needs a terminal that reports pointer motion (mode 1003). Without it, clicks and keys still work.

### For scripts and agents

The same command answers without opening anything, as text or as one JSON object:

```sh
disktide reclaim --json                 # build output and caches under your home, with how to remove each
disktide scan ~/Developer --depth 2     # largest folders
disktide files --min 500MB --older-than 90
disktide show ~/Downloads/old.iso       # open it in DiskTide in a new Rex tab
disktide help
```

These commands never remove or change anything. `reclaim` marks each candidate `rebuildable`, `redownloadable` or `review`, and gives a shell-quoted command that removes exactly what was measured. It gives none where the contents could not all be read, hold a source checkout, a browser profile or another volume, are in use or changed within the hour, or need a person. Rows say when they last changed and whether a running process is using them; simulators are listed by size and last use; merged Git worktrees, old temporary files and Chrome code-signing clones are included. `--safety` and `--category` filter, with a total for each safety level. A result with unreadable entries exits 4. Run one only after checking that you no longer need what it removes. `reclaim` always scans. `scan` and `files` reuse a scan under ten minutes old, including for folders inside it; `--fresh` scans again. `--timeout` bounds a scan (exit status 3, with partial totals). A folder named like a command needs a path, such as `disktide ./scan`.

To tell an agent about it, one line is enough: "Use `disktide help` to find what is taking disk space; ask me before removing anything."

### Previews

Space, Return on a file, or a second click opens a preview panel where the chart was. It follows the selection. Return again keeps the file open in a tab while you move on, and Left and Right switch tabs when there are several. `x` closes a tab, Escape or Space closes the panel, and `z` gives it the whole width.

On a tall terminal, the selected file also shows under the list, beside the chart, with no key needed. Click it to open the panel. Selecting a file there reads it, except a downloaded file (one macOS has quarantined) or one over 50 MB, which waits for Space.

| File | Shown |
| --- | --- |
| Text and code | Line numbers and simple highlighting of comments, strings, numbers and keywords. The first 512 KB or 5,000 lines. |
| Images | The picture |
| PDF | One page at a time. `[` `]` or Page Up and Page Down turn pages. |
| Video and audio | A frame, the length and the size in pixels |
| Anything else | The macOS thumbnail if there is one, otherwise the first 512 bytes in hex |

Wheel, Page Up, Page Down, `J` and `K` scroll. `O` opens the file in its default app, `f` shows it in Finder, `c` copies its path, quoted for a shell where it needs to be, and `p` shows it. Only pictures, video, audio, PDFs, plain text, source, `.docx`, `.xlsx`, `.pptx` and iWork documents open this way. `.doc`, `.xls`, `.ppt` and OpenDocument files can hold macros, so they open on a second `O`. Scripts, programs, web pages, macro-enabled Office formats, online-only files and everything else stay in Finder.

Pictures, and the ring chart itself, use the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/), which Rex supports. Other terminals get a coarse version drawn with half-block characters. In Rex, `O` uses `rex open` so the file opens on the computer you are sitting at. That needs Remote Control turned on in Rex. Without it, a session that did not come over SSH opens the file on the Mac running DiskTide.

The preview is the one place DiskTide reads file contents, and only for a file you select or open. It reads regular files, does not follow links, and never reads an online-only file, since that would download it. Control characters are removed before text reaches the terminal. Images, PDFs and video are decoded by macOS, in a second DiskTide process that is stopped if it takes more than 20 seconds.

The tab title follows the open folder. Terminals that support the [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status), such as Rex, also show when a scan is running, finished, failed or waiting on a folder that macOS has not opened. DiskTide reports itself as `disktide`.

A completed scan is saved in `~/Library/Caches/local.tanner.DiskTide/scans`, readable only by you, and opens at once next time. The header shows its age and `r` scans again. A stopped scan is not saved. The files contain file names, and deleting them is safe. Permission prompts apply to the terminal app, not to DiskTide.

## What is counted

Both views sum **regular files** under the chosen root, including hidden files and package contents. They exclude directory sizes. A folder’s value is the sum of counted descendants. The scan report covers the entire original selection even after drilling down.

| View | Per-file value | Interpretation |
| --- | --- | --- |
| Allocated | `st_blocks × 512` bytes | Blocks attributed to the file by the filesystem, in 512-byte units. No independent adjustment for shared extents, extended attributes or filesystem metadata. |
| Logical | `st_size` bytes | File length, including sparse holes. Compression, sparse regions, cloud placeholders and allocation rounding can all cause differences between the views. |

Display units are decimal (1 KB = 1,000 bytes, 1 GB = 1,000,000,000 bytes). A share divides the row’s bytes by the current folder’s measured bytes in the selected view. Values are rounded for display. A dash denotes a skipped or unknown size, or an undefined share when the total is zero. An actual measured zero displays as 0 B.

- The first regular-file name seen for each device and inode gets the bytes, including when the file has other links outside the selection. Additional hard links point to the first path and add nothing. Enumeration order can change attribution between sibling folders.
- Local APFS scans read metadata in batches with `getattrlistbulk`. Allocation uses `ATTR_FILE_ALLOCSIZE` in bytes and logical size uses `ATTR_FILE_DATALENGTH`. Compressed or dataless files, missing fields, mount points and exceptional entries fall back to `fstatat` with `AT_SYMLINK_NOFOLLOW`. Other filesystems use the original stream and stat path. An unsupported first batch falls back to a fresh directory stream. A later read failure preserves the accepted pages and reports a partial scan. Directory opens use read-only descriptors and `O_NOFOLLOW`. Each opened child is checked against its observed device and inode. Prefetched folders are checked again by name before use. Symbolic links, repeated directory identities, sockets, FIFOs, device nodes and other special entries contribute no bytes. File data is never opened for scanning. Terminal mode previews read the file you select or open.
- The root establishes the filesystem device. Entries on another `st_dev` are marked as skipped mounts. Scan that volume separately. The startup disk can span multiple APFS volumes. Selecting a specific data folder can cover content excluded when starting at the system root. Separate scans have independent identity tables and should not be added together.
- A completed scan can have intentional exclusions. Errors, interrupted enumeration, invalid names, unreadable directories, cancellation, an overflow or a full identity index produce a visible partial scan. Retained bytes describe the entries actually measured. No bytes are inferred for missing entries.

**These totals cannot predict space freed.** APFS clones have distinct inodes but can share physical extents. Per-file block counts can attribute the same storage to several files. Other hard links or snapshots may retain blocks when a name disappears. Snapshots outside the visible tree, filesystem overhead and other volumes sharing an APFS container affect free space. Finder and Disk Utility can also account differently for purgeable space. DiskTide does not enumerate snapshots, calculate exclusive extents or estimate reclaimable bytes.

## Limits and privacy

- The scanner keeps no disk index. The old 1.5-million-entry stop has been removed. A paged tree accounts for 288 MiB of detailed rows and reserves a further 16 MiB for shallow rows. These are accounting budgets, not RSS limits. Once space runs low, smaller records can still fit. Other entries share a **Summarized entries** row under their retained ancestor. These rows include measured bytes, skipped entries and error counts. No sizes are extrapolated. The chart, shares and totals still use both exact file measures.
- Select a summary row and choose **Scan This Folder** to start a new scan of its parent, replacing the current result. At the root use **Choose…** to select a smaller folder. A fresh scan has its own hard-link attribution. Finder actions for summaries reveal their real containing folder.
- An independent, sharded index stores full inode keys even for grouped entries, including files first seen with just one link. It has a 272 MiB capacity budget. If it fills the scan visibly stops with partial totals. It never forgets identities to continue counting. The active path is limited to 512 open levels. Exhausted descriptors or deeper paths are reported as errors. Arrays, strings, allocator overhead, prefetch pages, sorting and the UI also use memory.
- APFS prefetch uses six serial dispatch queues and at most 144 outstanding opens or results. Only the ordered traversal changes the totals. Cancelling interrupts waits for prefetched folders. A system call already in the kernel or sorting retained entries may delay completion. Dataless directories are left offline and reported as errors. Filesystem providers can delay even metadata requests.
- Scans walk a live filesystem. Files may change, disappear or reuse an inode during a scan. Totals are not an atomic snapshot. The scanner relies on the filesystem reporting stable device and inode numbers.
- The app has no file-removal or editing actions. Apart from the `disktide` link described above, it writes nothing outside its own caches and settings. The window app stores no scan database. Terminal mode saves its last complete scan of each folder. Neither sends telemetry. Showing a path in Finder is an explicit user action. macOS manages its own chooser, privacy and window state.

## Build and verify locally

Use the existing Xcode toolchain and a logged-in macOS desktop. The scripts use `xcrun swiftc` in Swift 6 mode, system frameworks, `iconutil` and local ad hoc signing. They install nothing and perform no dependency resolution. The scripts check for at least 6 GiB available and at most 512 MiB in `.build` before and between major steps. These checks are guards, not a filesystem quota. Generated modules and temporary test fixtures stay under `.build`.

```sh
./test.sh       # 41 core tests with small real fixtures and scripted errors
./build.sh      # optimized app for the current Mac architecture
./smoke.sh      # direct and Launch Services launches in the background
./preview.sh    # offscreen view checks and four PNGs under .build/previews
```

The builder updates only this project’s own output. Keep `.build/created-bundle` alongside an existing app for in-place rebuilds. The module cache is disposable. The staged app must pass strict signature verification. Documents file providers can attach `com.apple.FinderInfo` to the visible app afterward. This can make `codesign --verify --strict` reject the extra metadata. The visible copy is checked with normal signature verification and a Launch Services smoke test. A local build is neither Developer ID signed nor notarized. `Scripts/release.sh` signs, notarizes and publishes a release.

The tests cover sparse lengths and allocation, link loops, a replaced directory, hard-link attribution across branches and changing link counts, a FIFO, device boundaries, failed opens and interrupted reads, cancellation at three stages, partial totals, sorted navigation, chart geometry and overflow. Test code creates and cleans only its own synthetic fixtures. The smoke test scans the app’s own bundle and exits. The preview test checks the chooser configuration and captures Finder handoff URLs with a recording substitute. It leaves other windows alone.

Live clicks in the chooser, actual Finder selection, OS privacy prompts, remote filesystems and physical APFS clone or snapshot behavior were not exercised. Device boundaries and permission errors have deterministic synthetic tests. See [performance measurements](Benchmarks/RESULTS.md) for real traversal scope and access gaps. The preview images use synthetic files and a scripted progress state.

## License

MIT. See [LICENSE](LICENSE).
