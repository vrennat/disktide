import AppKit

// The --tui front end: raw mode, input and the scan thread. Read-only like the app.

nonisolated(unsafe) private var terminationSignal: sig_atomic_t = 0

private final class ScanJob: @unchecked Sendable {
    private let lock = NSLock()
    private var progress = ProgressInfo()
    private var result: DiskTree?
    private var task: Task<Void, Never>?

    // A task, not a thread: the scanner's way out of a folder that never
    // opens is Task.isCancelled, which a plain thread can never set.
    init(_ url: URL, _ measure: Measure) {
        task = Task.detached(priority: .userInitiated) { [self] in
            // Keep every row: the app's 288 MiB default summarized most of a
            // 5M-entry home folder. All of it peaks near 1.2 GB.
            let budget = ScanBudget(detailBytes: 2 << 30)
            let tree = Scanner(budget: budget, measure: measure).scan(url, cancelled: { Task.isCancelled }) { value in
                locked { progress = value }
            }
            locked { result = tree }
        }
    }
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
    func cancel() { task?.cancel() }
    var snapshot: (ProgressInfo, DiskTree?) { locked { (progress, result) } }
}

private func emit(_ text: String) {
    var bytes = Array(text.utf8)[...]
    while !bytes.isEmpty {
        let n = bytes.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { return }
        bytes = bytes.dropFirst(n)
    }
}

private func paint(_ lines: [String]) {
    // Synchronized update avoids flicker where the terminal supports it.
    var frame = "\u{1B}[?2026h\u{1B}[H"
    frame += lines.map { "\u{1B}[0m\u{1B}[2K" + $0 }.joined(separator: "\r\n")
    emit(frame + "\u{1B}[J\u{1B}[?2026l")
}

enum Terminal {
    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count <= 1, arguments.first?.hasPrefix("-") != true else {
            fputs("usage: disktide [folder]\n", stderr)
            return 2
        }
        // The scanner never follows links, so follow one given as the folder.
        let given = arguments.first ?? FileManager.default.currentDirectoryPath
        let resolved = realpath(given, nil)
        defer { free(resolved) }
        let url = URL(fileURLWithPath: resolved.map { String(cString: $0) } ?? given, isDirectory: true)
        var directory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
            fputs("disktide: not a folder: \(TerminalText.clean(url.path))\n", stderr)
            return 1
        }
        var saved = termios()
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1, tcgetattr(STDIN_FILENO, &saved) == 0 else {
            fputs("disktide: terminal mode needs an interactive terminal\n", stderr)
            return 1
        }
        setlocale(LC_CTYPE, "en_US.UTF-8")   // For wcwidth on non-ASCII names.
        for number in [SIGINT, SIGTERM, SIGHUP] { signal(number) { terminationSignal = $0 } }
        var raw = saved
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        // 1003 adds motion with no button held, which is what makes hover work.
        // A terminal without it still has clicks from 1000.
        emit("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?1000h\u{1B}[?1003h\u{1B}[?1006h" + TerminalTitle.save)
        defer {
            emit(ProgramStatus.clear.sequence + TerminalTitle.restore)
            emit("\u{1B}[?1006l\u{1B}[?1003l\u{1B}[?1000l\u{1B}[?25h\u{1B}[?1049l")
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved)
        }
        loop(url)
        return 0
    }

    private static func loop(_ root: URL) {
        let palette = TerminalPalette(truecolor: ["truecolor", "24bit"].contains(
            ProcessInfo.processInfo.environment["COLORTERM"] ?? ""))
        var measure = Measure.allocated
        let saves = DispatchGroup()
        defer { saves.wait() }   // Quitting must not cut a save short.
        paint(["Opening \(TerminalText.clean(root.path))…"])
        let saved = SavedScan.load(root)
        var savedAt = saved?.date
        var job: ScanJob? = saved == nil ? ScanJob(root, measure) : nil
        var state: TerminalState? = saved.map { TerminalState(tree: $0.tree) }
        var screen: TerminalScreen?
        var size = (0, 0)
        var dirty = true
        var status: String?
        var spin = 0
        var seen = (entries: -1, at: ContinuousClock.now)
        var painted = ContinuousClock.now - .seconds(1)
        var parser = KeyParser()
        var pointer: (column: Int, row: Int)?   // Nil once the keyboard takes over.
        var reported: ProgramStatus?
        var titled = root.path
        emit(TerminalTitle.sequence(titled))
        func report(_ status: ProgramStatus) {
            if status != reported { emit(status.sequence); reported = status }
        }

        while terminationSignal == 0 {
            var window = winsize()
            _ = ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &window)
            let now = (Int(window.ws_col), Int(window.ws_row))
            if now != size { size = now; dirty = true; emit("\u{1B}[2J") }

            if let running = job {
                let (progress, result) = running.snapshot
                if let result {
                    job = nil
                    state = TerminalState(tree: result, measure: measure)
                    savedAt = nil
                    // Only a scan that opened its folder and finished replaces a saved one.
                    let failure = result.items[0].problem
                    if result.end == .complete && failure == nil {
                        DispatchQueue.global(qos: .utility).async(group: saves) {
                            try? SavedScan.save(result)
                        }
                    }
                    status = result.end == .complete ? nil : "Scan stopped early. Sizes are partial."
                    if let path = result.stuckOn { status = "Stopped. macOS never opened \(path) (check its permission)" }
                    dirty = true
                    let name = result.items[0].name
                    report(result.end != .complete ? .idle : failure.map { .error("\(name): \($0)") }
                           ?? .done("\(name) · \(ByteText.short(result.stats.usage[measure]))"))
                } else if ContinuousClock.now - painted > .milliseconds(80) {
                    // Pointer motion wakes the loop far more often than this.
                    painted = .now
                    spin += 1
                    if progress.entries != seen.entries { seen = (progress.entries, .now) }
                    let stalled = ContinuousClock.now - seen.at > .seconds(5)
                    report(stalled ? .blocked("A folder is not responding. macOS may be asking for permission.")
                           : .working("Scanning \(root.path)"))
                    var lines = [
                        "\u{1B}[1m" + TerminalText.fit("Scanning \(root.path)", size.0) + "\u{1B}[0m",
                        TerminalText.fit("\(["|", "/", "-", "\\"][spin % 4]) \(progress.entries.formatted()) entries · "
                            + "\(ByteText.short(progress.usage[measure])) · \(progress.issues) errors", size.0),
                        "\u{1B}[2m" + TerminalText.fit(progress.current, size.0) + "\u{1B}[0m",
                        stalled ? "Not moving: a folder is not responding. Press esc to see which." : "",
                    ]
                    lines += progress.leaders.map {
                        TerminalText.fit(ByteText.short($0.usage[measure]), 10, right: true) + "  "
                            + TerminalText.fit($0.name + ($0.ongoing ? " (scanning)" : ""), size.0 - 12)
                    }
                    lines += ["", "\u{1B}[2m" + TerminalText.fit("esc stop and browse partial result  q quit", size.0)]
                    paint(Array(lines.prefix(size.1)))
                }
            }
            if dirty, job == nil, var current = state {
                let next = TerminalScreen(&current, width: size.0, height: size.1, palette: palette, status: status,
                                          age: savedAt.map { TerminalText.age(since: $0) }, pointer: pointer)
                state = current
                screen = next
                paint(next.lines)
                dirty = false
                let folder = current.tree.url(current.navigation.current).path
                if folder != titled { emit(TerminalTitle.sequence(folder)); titled = folder }
                if reported == nil { report(.idle) }   // Opened from a saved scan.
            }

            var waiting = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            var input = [Key]()
            if poll(&waiting, 1, parser.waiting ? 25 : 100) > 0 {
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = read(STDIN_FILENO, &buffer, buffer.count)
                if count <= 0 { return }
                input = parser.feed(Array(buffer[0..<count]))
            } else {
                input = parser.flush()
            }
            for key in input {
                if key == .char("q") || key == .char("\u{3}") {
                    job?.cancel()
                    return
                }
                if let running = job {
                    if key == .escape { running.cancel() }
                    continue
                }
                guard var current = state else { continue }
                report(.idle)   // The result has been seen.
                switch key {
                case .hover(let column, let row):
                    pointer = (column, row)
                    // Most motion stays on one target and needs no new frame.
                    if let screen, screen.layout.target(column: column, row: row) != screen.hover { dirty = true }
                    continue
                case .click(let column, let row), .wheel(_, let column, let row): pointer = (column, row)
                default: pointer = nil
                }
                status = nil
                dirty = true
                let page = max(1, size.1 - 5)
                switch key {
                case .up, .char("k"): current.move(-1)
                case .down, .char("j"): current.move(1)
                case .wheel(let delta, _, _): current.move(delta)
                case .pageUp: current.move(-page)
                case .pageDown: current.move(page)
                case .home, .char("g"): current.move(-current.ids.count)
                case .end, .char("G"): current.move(current.ids.count)
                case .enter, .right, .char("l"):
                    if let id = current.picked ?? current.selected { current.open(id) }
                case .left, .escape, .char("h"): current.back()
                case .char("m"):
                    current.toggleMeasure()
                    measure = current.measure
                case .char("r"):
                    job = ScanJob(root, measure)
                    state = nil
                    screen = nil
                    emit("\u{1B}[2J")
                    continue
                case .char("o"):
                    let target = current.tree.url(current.picked ?? current.selected ?? current.navigation.current)
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                    status = "Shown in Finder"
                case .click(let column, let row):
                    if let target = screen?.layout.target(column: column, row: row) { current.click(target) }
                default: break
                }
                state = current
            }
        }
        job?.cancel()
    }
}
