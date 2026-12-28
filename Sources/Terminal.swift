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

// Loads one preview off the main loop. A newer one cancels it.
private final class PreviewJob: @unchecked Sendable {
    struct Request: Equatable {
        let url: URL
        let page: Int
        let pixels: Int
        let peek: Bool   // Not asked for, so some files stay unread.
    }
    struct Result {
        let content: PreviewContent
        let png: Data?
    }
    let request: Request
    private let lock = NSLock()
    private var result: Result?
    private var task: Task<Void, Never>?

    init(_ request: Request, graphics: Bool) {
        self.request = request
        task = Task.detached(priority: .userInitiated) { [self] in
            let content = await FilePreview.load(request.url, page: request.page, pixels: request.pixels,
                                                 peek: request.peek)
            var png: Data?
            if graphics, case .picture(let picture) = content.body, !Task.isCancelled {
                png = TerminalGraphics.png(picture.image)
            }
            lock.withLock { result = Result(content: content, png: png) }
        }
    }
    func cancel() { task?.cancel() }
    var finished: Result? { lock.withLock { result } }
}

// Opening from Rex goes to the computer the user sits at, which can differ
// from the one holding the file. Rex refuses with its Remote Control setting
// off, so a session that did not come over SSH then opens the file here.
private func openFile(_ url: URL, later: @escaping @Sendable (String) -> Void) -> String {
    let name = TerminalText.clean(url.lastPathComponent)
    guard FilePreview.openable(url) else { return "Not opened: online only, or a type that could run something. Press f for Finder." }
    let environment = ProcessInfo.processInfo.environment
    let openHere: @Sendable () -> String = {
        NSWorkspace.shared.open(url) ? "Opened \(name)" : "Could not open \(name)"
    }
    guard environment["REX_BLOCK"] != nil else { return openHere() }
    let remote = environment["SSH_CONNECTION"] != nil
    let failed: @Sendable () -> Void = {
        later(remote ? "Not opened: turn on Remote Control in Rex under Settings > General."
              : openHere() + " on this Mac (Rex Remote Control is off)")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["rex", "open", url.path]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.terminationHandler = { if $0.terminationStatus != 0 { failed() } }
    do { try process.run() } catch { return openHere() }
    return "Opening \(name)…"
}

// A status that arrives from another thread.
private final class Notice: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ text: String) { lock.withLock { value = text } }
    func take() -> String? { lock.withLock { defer { value = nil }; return value } }
}

private func paint(_ lines: [String], graphics: String = "") {
    // Synchronized update avoids flicker where the terminal supports it.
    var frame = "\u{1B}[?2026h\u{1B}[H"
    frame += lines.map { "\u{1B}[0m\u{1B}[2K" + $0 }.joined(separator: "\r\n")
    emit(frame + "\u{1B}[J" + graphics + "\u{1B}[?2026l")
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
        var first = winsize()
        _ = ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &first)
        paint([TerminalText.fit("Opening \(root.path)…", Int(first.ws_col))])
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
        var graphics = false
        var zoomed = false
        var kept = PreviewTabs()   // Open tabs, while a rescan runs.
        var loading: PreviewJob?
        var decoding = [PreviewJob]()   // A dropped job runs on until its decoder returns.
        var shown: (request: PreviewJob.Request, result: PreviewJob.Result)?
        var wanted: (request: PreviewJob.Request, since: ContinuousClock.Instant)?
        var sent: (request: PreviewJob.Request, id: Int)?   // The picture the terminal holds.
        var picture = 0
        let firstPicture = Int(getpid()) % 100_000 * 2000 + 1000
        let notice = Notice()
        var wheel: (spec: ChartPicture, id: Int)?   // The chart the terminal holds.
        var wheels = 0
        defer {
            if let wheel { emit(TerminalGraphics.delete(id: wheel.id)) }
            FilePreview.removeCopies()   // A decode cut off by quitting cannot.
            loading?.cancel()
            if let sent { emit(TerminalGraphics.delete(id: sent.id)) }
        }
        // Every terminal answers about its device, after any graphics reply.
        emit(TerminalGraphics.query + "\u{1B}[c")
        parser.negotiating = true
        emit(TerminalTitle.sequence(titled))
        func report(_ status: ProgramStatus) {
            if status != reported { emit(status.sequence); reported = status }
        }

        while terminationSignal == 0 {
            var window = winsize()
            _ = ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &window)
            let now = (Int(window.ws_col), Int(window.ws_row))
            // Clearing the screen drops pictures, so send the next one again.
            if now != size { size = now; dirty = true; sent = nil; wheel = nil; emit("\u{1B}[2J") }
            var cell = CellSize()
            if window.ws_col > 0, window.ws_row > 0, window.ws_xpixel >= window.ws_col, window.ws_ypixel >= window.ws_row {
                cell = CellSize(width: Int(window.ws_xpixel / window.ws_col), height: Int(window.ws_ypixel / window.ws_row))
            }
            if let text = notice.take() { status = text; dirty = true }

            // Load what the active tab asks for, once the selection settles.
            let looking = state?.peek(width: size.0, height: size.1).map {
                PreviewTab(url: $0, note: FilePreview.held($0))
            }
            if let tab = state?.preview.current ?? looking, tab.note == nil {
                // Twice the cell size keeps pictures sharp on dense screens.
                let request = PreviewJob.Request(url: tab.url, page: tab.page,
                                                 pixels: max(size.0 * cell.width, size.1 * cell.height) * 2,
                                                 peek: state?.preview.current == nil)
                if wanted?.request != request { wanted = (request, .now); dirty = true }
                if shown?.request != request, loading?.request != request,
                   let wanted, ContinuousClock.now - wanted.since > .milliseconds(80) {
                    loading?.cancel()
                    loading = nil
                    // Two at most, so passing over slow files cannot pile them up.
                    decoding.removeAll { $0.finished != nil }
                    if decoding.count < 2 {
                        loading = PreviewJob(request, graphics: graphics)
                        decoding.append(loading!)
                    }
                }
                if let running = loading, let result = running.finished {
                    shown = (running.request, result)
                    loading = nil
                    dirty = true
                }
            } else {
                loading?.cancel()
                loading = nil
                wanted = nil
            }

            if let running = job {
                let (progress, result) = running.snapshot
                if let result {
                    job = nil
                    state = TerminalState(tree: result, measure: measure, preview: kept)
                    kept = PreviewTabs()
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
                        TerminalText.fit(stalled ? "Not moving: a folder is not responding. Press esc to see which." : "",
                                         size.0),
                    ]
                    lines += progress.leaders.map {
                        TerminalText.fit(TerminalText.fit(ByteText.short($0.usage[measure]), 10, right: true) + "  "
                                         + $0.name + ($0.ongoing ? " (scanning)" : ""), size.0)
                    }
                    lines += ["", "\u{1B}[2m" + TerminalText.fit("esc stop and browse partial result  q quit", size.0)]
                    paint(Array(lines.prefix(size.1)))
                }
            }
            if dirty, job == nil, var current = state {
                var view: PreviewView?
                var ready: PreviewJob.Result?
                var tabs = current.preview
                let look = current.peek(width: size.0, height: size.1)
                if let look { tabs.follow(look, note: FilePreview.held(look)) }
                if let tab = tabs.current {
                    if let note = tab.note {
                        ready = .init(content: PreviewContent(meta: "Not read", body: .note(note)), png: nil)
                    } else if shown?.request.url == tab.url {
                        ready = shown?.result   // Keeps the last page up while the next one loads.
                    }
                    view = PreviewView(tabs: tabs, content: ready?.content, graphics: graphics,
                                       cell: cell, zoomed: zoomed, inline: look != nil)
                }
                let next = TerminalScreen(&current, width: size.0, height: size.1, palette: palette, status: status,
                                          age: savedAt.map { TerminalText.age(since: $0) }, pointer: pointer,
                                          preview: view, smooth: graphics ? cell : nil)
                state = current
                screen = next
                var drawing = ""
                var behind = false
                if let place = next.picture, let png = ready?.png, let request = shown?.request {
                    if sent?.request != request {
                        if let sent { drawing += TerminalGraphics.delete(id: sent.id) }
                        picture += 1
                        sent = (request, firstPicture + picture % 1000)
                        drawing += TerminalGraphics.transmit(png, id: firstPicture + picture % 1000)
                    }
                    drawing += TerminalGraphics.place(id: sent!.id, column: place.column, row: place.row,
                                                      fit: (place.columns, place.rows, place.byWidth))
                } else if let old = sent {
                    drawing += TerminalGraphics.delete(id: old.id)
                    sent = nil
                }
                if let (spec, chart) = next.smooth {
                    let old = wheel
                    // Held keys outrun the drawing, so only the last one gets a new wheel.
                    var queued = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                    behind = wheel?.spec != spec && poll(&queued, 1, 0) > 0
                    if wheel?.spec != spec, !behind, let png = spec.image(chart).flatMap(TerminalGraphics.png) {
                        wheels += 1
                        // Ids of its own, apart from the preview's.
                        wheel = (spec, firstPicture + 1000 + wheels % 1000)
                        drawing += TerminalGraphics.transmit(png, id: wheel!.id)
                    }
                    if let wheel {
                        drawing += TerminalGraphics.place(id: wheel.id, column: 0, row: TerminalLayout.top,
                                                          fit: (spec.columns, spec.rows, true))
                    }
                    // The old one goes only once the new one covers it.
                    if let old, old.id != wheel?.id { drawing += TerminalGraphics.delete(id: old.id) }
                } else if let old = wheel {
                    drawing += TerminalGraphics.delete(id: old.id)
                    wheel = nil
                }
                paint(next.lines, graphics: drawing)
                dirty = behind
                let folder = current.tree.url(current.navigation.current).path
                if folder != titled { emit(TerminalTitle.sequence(folder)); titled = folder }
                if reported == nil { report(.idle) }   // Opened from a saved scan.
            }

            var waiting = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            var input = [Key]()
            let idle = loading == nil && (wanted == nil || wanted?.request == shown?.request)
            if poll(&waiting, 1, parser.waiting ? 25 : idle ? 100 : 20) > 0 {
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = read(STDIN_FILENO, &buffer, buffer.count)
                if count <= 0 { return }
                input = parser.feed(Array(buffer[0..<count]))
            } else {
                input = parser.flush()
                if parser.takeProbe() { emit("\u{1B}[c") }
            }
            for key in input {
                if key == .char("q") || key == .char("\u{3}") {
                    job?.cancel()
                    return
                }
                if key == .graphics {
                    // Anything already loaded has no picture data: load it again.
                    graphics = true
                    shown = nil
                    loading = nil
                    wanted = nil
                    dirty = true
                    continue
                }
                if let running = job {
                    if key == .escape { running.cancel() }
                    continue
                }
                guard var current = state else { continue }
                report(.idle)   // The result has been seen.
                var overPanel = false
                switch key {
                case .hover(let column, let row):
                    pointer = (column, row)
                    // Most motion stays on one target and needs no new frame.
                    if let screen, screen.layout.target(column: column, row: row) != screen.hover { dirty = true }
                    continue
                case .click(let column, let row), .wheel(_, let column, let row):
                    pointer = (column, row)
                    switch screen?.layout.target(column: column, row: row) {
                    // The wheel over a peek still moves the selection.
                    case .preview?, .tab?, .closeTab?: overPanel = current.preview.isOpen
                    default: break
                    }
                default: pointer = nil
                }
                status = nil
                dirty = true
                let page = max(1, size.1 - 5)
                let open = current.preview.isOpen
                let pages = shown?.result.content.pages ?? 1
                // The file that keys act on: the open preview, or the selection.
                let target = current.preview.current?.url
                    ?? current.tree.url(current.picked ?? current.selected ?? current.navigation.current)
                func scroll(_ delta: Int) { current.preview.scroll(by: delta, limit: screen?.maxScroll ?? 0) }
                // Page keys turn a PDF's pages and scroll anything else.
                func read(_ delta: Int) {
                    if pages > 1 { current.preview.turn(delta, pages: pages) }
                    else { scroll(delta * page) }
                }
                func activate() {
                    guard let id = current.picked ?? current.selected else { return }
                    if current.tree.items[id].kind == .folder {
                        current.open(id)
                        if current.preview.isOpen { current.followSelection() }
                    } else {
                        // The first Return shows the file, the next keeps its tab.
                        if current.preview.current?.url == current.tree.url(id) { current.preview.keep() }
                        current.followSelection()
                    }
                }
                var moved = false
                switch key {
                case .up, .char("k"): current.move(-1); moved = true
                case .down, .char("j"): current.move(1); moved = true
                case .wheel(let delta, _, _):
                    if overPanel { scroll(delta) } else { current.move(delta); moved = true }
                case .pageUp: if open { read(-1) } else { current.move(-page) }
                case .pageDown: if open { read(1) } else { current.move(page) }
                case .char("K"): scroll(-1)
                case .char("J"): scroll(1)
                case .char("["): current.preview.turn(-1, pages: pages)
                case .char("]"): current.preview.turn(1, pages: pages)
                case .home, .char("g"): current.move(-current.ids.count); moved = true
                case .end, .char("G"): current.move(current.ids.count); moved = true
                case .enter, .char("l"): activate()
                case .right: if current.preview.tabs.count > 1 { current.preview.cycle(1) } else { activate() }
                case .left where current.preview.tabs.count > 1: current.preview.cycle(-1)
                case .escape where open: current.preview.closeAll()
                case .left, .escape, .char("h"): current.back(); moved = true
                case .char(" "): if open { current.preview.closeAll() } else { current.followSelection() }
                case .char("x"): current.preview.close(current.preview.active)
                case .char("z"): zoomed.toggle()
                case .char("m"):
                    current.toggleMeasure()
                    measure = current.measure
                    moved = true
                case .char("r"):
                    job = ScanJob(root, measure)
                    kept = current.preview
                    state = nil
                    screen = nil
                    shown = nil
                    wanted = nil
                    sent = nil
                    wheel = nil
                    emit("\u{1B}[2J")
                    continue
                case .char("o"), .char("f"):
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                    status = "Shown in Finder"
                case .char("O") where open: status = openFile(target) { notice.set($0) }
                // A newline in a pasted name could run what follows it.
                case .char("c") where target.path.unicodeScalars.contains(where: {
                    [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }):
                    status = "Not copied: the name has control characters"
                case .char("c"):
                    // OSC 52 sets the clipboard of the computer showing the terminal.
                    emit("\u{1B}]52;c;\(Data(TerminalText.quoted(target.path).utf8).base64EncodedString())\u{7}")
                    status = "Path copied"
                case .char("p"): status = target.path
                case .click(let column, let row):
                    guard let hit = screen?.layout.target(column: column, row: row) else { break }
                    switch hit {
                    case .tab(let index): current.preview.select(index)
                    case .closeTab(let index): current.preview.close(index)
                    case .preview: if !open { current.followSelection() }
                    // A second click on a file previews it.
                    case .row(let id) where current.tree.items[id].kind != .folder && id == current.selected:
                        current.followSelection()
                    default:
                        current.click(hit)
                        moved = true
                    }
                default: break
                }
                if moved && current.preview.isOpen { current.followSelection() }
                state = current
            }
        }
        job?.cancel()
    }
}
