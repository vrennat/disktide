import Foundation
import Darwin

private struct TestError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { self.errorDescription = message }
}
private func expect(_ ok: @autoclosure () throws -> Bool, _ message: String,
                    file: StaticString = #fileID, line: UInt = #line) throws {
    if try !ok() { throw TestError("\(file):\(line) — \(message)") }
}

private func folder(_ inode: UInt64, device: Int32 = 7) -> Metadata {
    Metadata(identity: FileID(device: device, inode: inode), kind: .folder)
}
private func file(_ inode: UInt64, _ blocks: Int64, _ length: Int64) -> Metadata {
    Metadata(identity: FileID(device: 7, inode: inode), kind: .file,
             usage: Usage(allocated: blocks * 512, logical: length))
}
private final class Script: DirectoryCursor {
    var identity: FileID
    var names: [String]
    let entries: [String: Metadata]
    let folders: [String: Script]
    var opens = [String]()
    var failEnd = false
    var atEnd: (() -> Void)?
    var afterRead: (() -> Void)?
    init(_ inode: UInt64, _ contents: [(String, Metadata)], _ children: [String: Script] = [:]) {
        identity = folder(inode).identity
        names = contents.map(\.0)
        entries = Dictionary(uniqueKeysWithValues: contents)
        folders = children
    }
    func next() throws -> String? {
        if !names.isEmpty { return names.removeFirst() }
        atEnd?()
        if failEnd { throw TestError("Read interrupted") }
        return nil
    }
    func inspect(_ name: String) throws -> Metadata {
        afterRead?()
        if name == "vanished" { throw TestError("Missing entry") }
        return entries[name]!
    }
    func descend(_ name: String, expected: FileID) throws -> any DirectoryCursor {
        opens.append(name)
        guard let child = folders[name] else { throw TestError("Permission denied") }
        return child
    }
}

private let base = URL(fileURLWithPath: "/fixture", isDirectory: true)
private func run(_ root: Script, cancel: () -> Bool = { false }) -> DiskTree {
    Scanner { _ in root }.scan(base, cancelled: cancel)
}

@main enum CoreTests {
    static func main() {
        // The preview test runs this binary as the helper.
        if CommandLine.arguments.dropFirst().first == PreviewProcess.flag {
            exit(PreviewProcess.serve(Array(CommandLine.arguments.dropFirst(2))))
        }
        let tests: [(String, () throws -> Void)] = [
            ("real files, sparse length, directory, hard link, symlink loop and FIFO", realFiles),
            ("root symlink and replacement during traversal", replacement),
            ("permission, metadata and partial directory failures", failures),
            ("unopenable root", rootFailure),
            ("device boundary and repeated folder", boundaries),
            ("both measures, hard link order and sorting", hardLinks),
            ("cancellation, retained totals and drill/back", cancellation),
            ("pre-cancellation", preCancel),
            ("hard link added mid-scan", changingLinks),
            ("cancellation at final directory read", lateCancel),
            ("empty folder", emptyFolder),
            ("sector proportions and hit testing", chart),
            ("sub-pixel grouping", grouped),
            ("overflow and size labels", sizes),
            ("grouped files, nested errors, mounts and cross-group hard links", summaries),
            ("memory stop and grouped cancellation", boundedMemory),
            ("rankings during grouped scans", rankings),
            ("bulk metadata matches no-follow stats across pages", bulkParity),
            ("malformed bulk data", malformedPage),
            ("offline placeholders and depth limits", offline),
            ("both measures survive partial pages and summarized subtrees", deepSummary),
            ("cancel while waiting on a blocked worker", cancelBlocked),
            ("prefetched name replaced before consumption", prefetchedReplacement),
            ("terminal layout, hit testing, navigation and hostile names", terminal),
            ("terminal input split at every byte", terminalInput),
            ("terminal hover previews without selecting and agrees with clicks", terminalHover),
            ("terminal chart matches the window's grouping and rests in full color", terminalColors),
            ("terminal status and title", terminalStatus),
            ("preview tabs follow the selection until kept", previewTabs),
            ("preview reads text safely and refuses what it should not read", previewFiles),
            ("agent commands report sizes, files and candidates without writing", agentCommands),
            ("preview helper returns content and is killed when it stalls", previewHelper),
            ("preview panel fits, clicks and places pictures", previewScreen),
            ("tall terminals show the selection beside the chart", peeking),
            ("the chart is a picture where the terminal draws them", smoothChart),
            ("downloaded and huge files wait for Space", heldBack),
            ("graphics reply split at every byte is never typed keys", graphicsReply),
            ("slow, endless and awkward input stays in bounds", hostileInput),
            ("highlighting keeps every character", highlighting),
            ("saved scan round trip and damaged files", savedScan),
            ("disktide command link and arguments", command)
        ]
        var failuresSeen = 0
        for (label, test) in tests {
            do { try test(); print("PASS", label) }
            catch { print("FAIL", label, error.localizedDescription); failuresSeen += 1 }
        }
        if failuresSeen > 0 { exit(1) }
        print("\(tests.count) core tests passed")
    }

    private static func fixture(_ work: (URL) throws -> Void) throws {
        let fm = FileManager.default
        // Resolved, as the scanned root is: /var is a link.
        let temporary = realpath(fm.temporaryDirectory.path, nil)!
        defer { free(temporary) }
        let root = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appendingPathComponent("DiskTide-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try work(root)
    }

    private static func realFiles() throws {
        try fixture { root in
            let fm = FileManager.default
            let inner = root.appendingPathComponent("à folder")
            try fm.createDirectory(at: inner, withIntermediateDirectories: false)
            let small = inner.appendingPathComponent("🦦.bin")
            let sparse = root.appendingPathComponent(".hidden")
            try Data(repeating: 7, count: 8193).write(to: small)
            try fm.linkItem(at: small, to: root.appendingPathComponent("second"))
            try fm.createSymbolicLink(at: inner.appendingPathComponent("loop"), withDestinationURL: root)
            try expect(mkfifo(root.appendingPathComponent("pipe").path, 0o600) == 0, "mkfifo")
            try Data().write(to: sparse)
            let handle = try FileHandle(forWritingTo: sparse)
            try handle.truncate(atOffset: 1_000_000)
            try handle.close()
            var x = stat(), y = stat()
            try expect(lstat(small.path, &x) == 0 && lstat(sparse.path, &y) == 0, "stat")
            let before = try fm.contentsOfDirectory(atPath: root.path).sorted()
            var updates = [ProgressInfo]()
            let tree = Scanner().scan(root, progress: { updates.append($0) })
            try expect(!tree.partial && tree.stats.files == 2 && tree.stats.entries == 6, "entry counts")
            try expect(tree.stats.hardLinks == 1 && tree.stats.symlinks == 1 && tree.stats.special == 1, "skips")
            try expect(tree.items[0].usage == Usage(allocated: (x.st_blocks + y.st_blocks) * 512,
                                                   logical: 1_008_193), "measured sizes")
            try expect(updates.last?.usage == tree.items[0].usage, "progress")
            let after = try fm.contentsOfDirectory(atPath: root.path).sorted()
            let data = try Data(contentsOf: small)
            try expect(before == after && data == Data(repeating: 7, count: 8193), "fixture intact")
        }
    }

    private static func replacement() throws {
        try fixture { root in
            let fm = FileManager.default
            let child = root.appendingPathComponent("child", isDirectory: true)
            try fm.createDirectory(at: child, withIntermediateDirectories: false)
            let cursor = try LocalDirectory(root)
            let key = try cursor.inspect("child").identity
            try fm.moveItem(at: child, to: root.appendingPathComponent("moved"))
            try fm.createSymbolicLink(atPath: child.path, withDestinationPath: root.path)
            let followed = try? cursor.descend("child", expected: cursor.identity)
            try expect(followed == nil && Scanner().scan(child).partial, "no symlink root or descent")
            try fm.removeItem(at: child)
            try fm.createDirectory(at: child, withIntermediateDirectories: false)
            let changed = try? cursor.descend("child", expected: key)
            try expect(changed == nil, "identity changed")
        }
    }

    private static func failures() throws {
        let half = Script(2, [("kept", file(10, 2, 92))])
        half.failEnd = true
        let root = Script(1, [("half", folder(2)), ("denied", folder(3)),
                              ("vanished", file(11, 1, 1)), ("ok", file(12, 4, 18))], ["half": half])
        let t = run(root)
        try expect(t.end == .complete && t.partial && t.stats.issues == 3 && t.items[0].issueCount == 3 && t.issues == [1,3,4], "issues")
        try expect(t.items[0].usage == Usage(allocated: 3072, logical: 110), "retained")
        try expect(t.detail(1) == "Read interrupted" && t.detail(3) == "Permission denied" &&
                   t.items[4].kind == .unavailable, "visible reasons")
    }

    private static func rootFailure() throws {
        let t = Scanner { _ in throw TestError("No permission") }.scan(base)
        try expect(t.partial && t.stats.entries == 0 && t.detail(0) == "No permission", "root error")
    }

    private static func boundaries() throws {
        let root = Script(1, [("other", folder(1, device: 8)), ("loop", folder(1))])
        let t = run(root)
        try expect(root.opens.isEmpty && t.stats.mounts == 1 && t.stats.revisited == 1, "no opens")
        try expect(t.items[1].kind == .mount && t.items[2].kind == .revisited(0), "exclusions")
    }

    private static func hardLinks() throws {
        for first in ["left", "right"] {
            let second = first == "left" ? "right" : "left"
            let linked = file(9, 8, 64)
            let root = Script(1, [(first, folder(2)), (second, folder(3)), ("sparse", file(8, 0, 10000))],
                              [first: Script(2, [("a", linked)]), second: Script(3, [("b", linked)])])
            let t = run(root)
            try expect(t.stats.files == 2 && t.stats.hardLinks == 1, "dedup")
            try expect(t.items[0].usage == Usage(allocated: 4096, logical: 10064), "both totals")
            try expect(t.items[0].order(.allocated).first == 1 && t.items[0].order(.logical).first == 5, "sort")
            try expect(t.detail(4).hasSuffix("/\(first)/a"), "duplicate attribution")
        }
    }

    private static func cancellation() throws {
        var stop = false
        let deep = Script(3, [("found", file(4, 8, 22)), ("later", file(5, 3, 9))])
        deep.afterRead = { stop = true }
        let root = Script(1, [("sub", folder(2))], ["sub": Script(2, [("deep", folder(3))], ["deep": deep])])
        let t = run(root, cancel: { stop })
        try expect(t.end == .cancelled && t.partial && t.stats.entries == 3, "cancel")
        try expect(t.items.prefix(3).allSatisfy { $0.unfinished && $0.usage.logical == 22 }, "unwind")
        try expect(t.trail(3) == [0,1,2,3] && t.url(3).path == "/fixture/sub/deep/found", "path")
        var nav = Navigation()
        nav.visit(3, in: t)
        try expect(nav.current == 2 && nav.selection == 3, "outer file")
        nav.back()
        try expect(nav.current == 0 && nav.selection == nil && !nav.canGoBack, "back")
        nav.visit(1, in: t); nav.visit(2, in: t); nav.back()
        try expect(nav.current == 1, "drill back")
    }

    private static func preCancel() throws {
        var opens = 0
        let t = Scanner { _ in opens += 1; return Script(1, []) }.scan(base, cancelled: { true })
        try expect(opens == 0 && t.end == .cancelled && t.partial && t.items[0].unfinished, "cancel before open")
    }

    private static func changingLinks() throws {
        try fixture { dir in
            let original = dir.appendingPathComponent("original")
            try Data(repeating: 1, count: 22).write(to: original)
            let cursor = try LocalDirectory(dir)
            let first = try cursor.inspect("original")
            try FileManager.default.linkItem(at: original, to: dir.appendingPathComponent("later"))
            let other = try cursor.inspect("later")
            let script = Script(1, [("initial", first), ("later", other)])
            // Give the script the real device for this pair of observations.
            script.identity = FileID(device: first.identity.device, inode: cursor.identity.inode)
            let t = run(script)
            try expect(t.stats.hardLinks == 1 && t.stats.files == 1 && t.stats.usage.logical == 22, "dynamic hard link")
        }
    }

    private static func lateCancel() throws {
        let root = Script(1, [("a", file(2, 1, 1)), ("z", file(3, 5, 2))])
        var stop = false
        root.atEnd = { stop = true }
        let t = run(root, cancel: { stop })
        try expect(t.end == .cancelled && t.items[0].unfinished && t.stats.files == 2, "finalization cancelled")
        try expect(t.items[0].children == [2,1], "retained list sorted")
    }

    private static func emptyFolder() throws {
        let empty = run(Script(1, []))
        try expect(!empty.partial && Rings(tree: empty, focus: 0, measure: .logical).sectors.isEmpty, "empty")
    }

    private static func chart() throws {
        let t = run(Script(1, [("a", folder(2)), ("b", file(4, 1, 3))], ["a": Script(2, [("deep", file(3, 3, 1))])]))
        let rings = Rings(tree: t, focus: 0, measure: .allocated)
        try expect(rings.sectors.count == 3 && rings.sectors[0].end == 0.75, "proportion")
        try expect(rings.hit(x: 0.47, y: 0)?.id == 1 && rings.hit(x: 0.8, y: 0)?.id == 2, "level")
        try expect(rings.hit(x: -0.32, y: -0.32)?.id == 3 && rings.hit(x: 0, y: 0) == nil, "wrap")
        try expect(Rings(tree: t, focus: 0, measure: .logical).sectors.first?.id == 3, "measure switch")
    }

    private static func grouped() throws {
        let t = run(Script(1, [("large", file(2, 9999, 9999)), ("tiny", file(3, 1, 1))]))
        let r = Rings(tree: t, focus: 0, measure: .logical)
        try expect(r.sectors.last?.grouped == true && r.sectors.last?.end == 1, "tiny tail")
    }

    private static func sizes() throws {
        var size = Usage(allocated: .max, logical: 1)
        try expect(!size.add(Usage(allocated: 10, logical: 1)) && size.allocated == .max, "saturation")
        try expect(ByteText.short(1000) == "1 KB" && ByteText.short(0) == "0 B", "decimal units")
        try expect(ByteText.share(1, of: 4) == "25%" && ByteText.share(0, of: 0) == "—", "share")
    }

    private static func summaries() throws {
        let group = Script(2, [("a", file(10, 4, 312)), ("bad", folder(8)), ("mount", folder(2, device: 9)),
                               ("child", folder(5)), ("unknown", folder(6))],
                           ["child": Script(5, [("b", file(17, 7, 45))])])
        let root = Script(1, [("fold", folder(2)), ("copy", file(10, 4, 312)), ("extra", file(11, 2, 74))], ["fold": group])
        let t = Scanner(budget: ScanBudget(detailBytes: 0, shallowBytes: 0)) { _ in root }.scan(base)
        try expect(t.stats.usage == Usage(allocated: 6656, logical: 431) && t.items[0].usage == t.stats.usage, "nested exact totals")
        try expect(t.stats.issues == 2 && t.items[0].issueCount == 2 && t.partial, "hidden failures")
        try expect(t.stats.hardLinks == 1 && t.stats.mounts == 1 && t.stats.grouped == 9, "hidden skip accounting")
        try expect(t.items.count == 2 && t.items[1].kind == .group && t.url(1) == base, "summary path")
        let second = Script(1, [("saved", file(2, 8, 60)), ("hidden", file(2, 8, 60)), ("more", file(3, 0, 99))])
        let bytes = MemoryLayout<Item>.stride + 64 + 5
        let mixed = Scanner(budget: ScanBudget(detailBytes: bytes, shallowBytes: 0)) { _ in second }.scan(base)
        try expect(mixed.items[1].kind == .file && mixed.items[2].usage.logical == 99 &&
                   mixed.stats.hardLinks == 1 && mixed.items[0].usage.logical == 159, "cross-group hardlink")
    }

    private static func boundedMemory() throws {
        let root = Script(1, [("a", file(3, 8, 42)), ("b", file(4, 2, 100))])
        let t = Scanner(budget: ScanBudget(indexBytes: 0)) { _ in root }.scan(base)
        try expect(t.end == .memory && t.partial && t.items[0].unfinished, "index partial flag")
        var stop = false
        let sub = Script(2, [("found", file(7, 6, 112)), ("later", file(8, 1, 2))])
        sub.afterRead = { stop = true }
        let c = Scanner(budget: ScanBudget(detailBytes: 0, shallowBytes: 0)) { _ in
            Script(1, [("sub", folder(2))], ["sub": sub])
        }.scan(base, cancelled: { stop })
        try expect(c.end == .cancelled && c.stats.files == 1 && c.items[0].usage == c.stats.usage &&
                   c.items[0].usage.logical == 112, "cancel retained group")
    }

    private static func rankings() throws {
        let long = String(repeating: "a", count: 225)
        let child = Script(2, [("small", file(4, 10, 10)), ("more", file(5, 1, 11))])
        child.afterRead = { usleep(110000) }
        let root = Script(1, [(long, file(3, 90, 90)), ("b", folder(2))], ["b": child])
        var observations = [Int64]()
        let t = Scanner(budget: ScanBudget(detailBytes: 0, shallowBytes: 250)) { _ in root }
            .scan(base, progress: { value in
                if let b = value.leaders.first(where: { $0.name == "b" && $0.ongoing }) {
                    observations.append(b.usage.logical)
                }
            })
        try expect(observations.first == 10 && t.stats.usage.logical == 111, "exclude previous grouped sibling")
    }

    private static func bulkParity() throws {
        try fixture { root in
            let fm = FileManager.default
            for i in 0..<600 { try Data().write(to: root.appendingPathComponent("name-\(i).bin")) }
            let file = root.appendingPathComponent("with-fork")
            try Data(repeating: 0x33, count: 9192).write(to: file)
            try Data(repeating: 0x55, count: 5100).write(to: URL(fileURLWithPath: file.path + "/..namedfork/rsrc"))
            try fm.linkItem(at: file, to: root.appendingPathComponent("other-name"))
            try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
            let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw TestError("open") }
            defer { close(fd) }
            let batch = try BulkPage.read(fd)
            try expect(batch.contains { $0.metadata?.kind == .file } && batch.count < 600, "real bulk page")
            let fast = Scanner().scan(root)
            let slow = Scanner { try LocalDirectory($0, bulk: false) }.scan(root)
            try expect(!fast.partial && !slow.partial && fast.stats.entries == 603 && fast.stats.files == 601,
                       "all pages accounted")
            try expect(fast.stats.usage == slow.stats.usage && fast.stats.hardLinks == slow.stats.hardLinks &&
                       fast.stats.symlinks == slow.stats.symlinks, "resource fork and link parity")
        }
    }

    private static func malformedPage() throws {
        for bad: [UInt32] in [[0], [100,0,0,0,0,0], [32,1,0,0,0,0,UInt32.max,3], [32,1,0,0,0,0,9,4]] {
            let decoded = bad.withUnsafeBytes { try? BulkPage.decode($0, count: 1) }
            try expect(decoded == nil, "reject malformed bulk field")
        }
    }

    private static func prefetchedReplacement() throws {
        try fixture { root in
            let fm = FileManager.default
            let child = root.appendingPathComponent("branch", isDirectory: true)
            try fm.createDirectory(at: child, withIntermediateDirectories: false)
            let cursor = try LocalDirectory(root)
            guard let name = try cursor.next() else { throw TestError("no child") }
            let key = try cursor.inspect(name).identity
            usleep(100000)
            try fm.moveItem(at: child, to: root.appendingPathComponent("old"))
            try fm.createSymbolicLink(atPath: child.path, withDestinationPath: root.path)
            let stale = try? cursor.descend(name, expected: key)
            try expect(stale == nil, "stale prefetched identity")
        }
    }

    private static func cancelBlocked() throws {
        let pool = PrefetchPool(width: 1)
        let gate = DispatchSemaphore(value: 0)
        guard let ticket = pool.submit({
            gate.wait()
            throw TestError("unexpected completion")
        }) else { throw TestError("worker not scheduled") }
        defer { gate.signal(); pool.stop() }
        do {
            _ = try ticket.take(cancelled: { true })
            throw TestError("ignored cancellation")
        } catch is CancellationError {}
    }

    private static func offline() throws {
        var placeholder = folder(2)
        placeholder.placeholder = true
        let root = Script(1, [("cloud", placeholder), ("dir", folder(3)), ("kept", file(7, 8, 222))])
        let t = Scanner(budget: ScanBudget(maxDepth: 1)) { _ in root }.scan(base)
        try expect(t.partial && t.stats.issues == 2 && t.stats.errorCounts["Cloud-only folder left offline"] == 1,
                   "visible cloud issue")
        try expect(root.opens.isEmpty && t.items[0].usage.logical == 222, "skip provider, continue local file")
    }

    private static func terminal() throws {
        let child = Script(2, [("big\u{1B}[2J", file(11, 80, 40000))])
        let root = Script(1, [("dir", folder(2)), ("small", file(12, 8, 100))], ["dir": child])
        var state = TerminalState(tree: run(root))
        for (width, height) in [(120, 40), (60, 20), (10, 3), (0, 0)] {
            let screen = TerminalScreen(&state, width: width, height: height, palette: TerminalPalette())
            try expect(screen.lines.count <= height, "fits height")
            for line in screen.lines {
                let plain = line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                try expect(!plain.contains("\u{1B}"), "names cannot inject escapes")
                try expect(TerminalText.width(plain) <= width || width < 20, "fits width: \(plain)")
            }
        }
        let screen = TerminalScreen(&state, width: 120, height: 40, palette: TerminalPalette(truecolor: false))
        let chart = screen.layout.chart!
        // Just right of noon on the inner ring is the largest child.
        let hit = chart.hit(column: chart.columns / 2 + 1, row: chart.rows / 2 - Int(Double(min(chart.columns, chart.rows * 2)) * 0.12))
        try expect(hit?.id == state.selected, "chart click finds the largest folder")
        state.click(.slice(hit!))
        try expect(state.navigation.current == hit!.id, "one click opens a folder")
        state.back()
        state.open(state.selected!)
        try expect(state.ids.count == 1 && state.navigation.canGoBack, "drill in")
        state.back()
        try expect(state.navigation.current == 0 && state.cursor == 0, "back")
    }

    private static func terminalInput() throws {
        // Motion, press, release, wheel, arrow, letter.
        let bytes = Array("\u{1B}[<35;10;20M\u{1B}[<0;10;20M\u{1B}[<0;10;20m\u{1B}[<65;3;4M\u{1B}[Aj".utf8)
        let wanted: [Key] = [.hover(column: 9, row: 19), .click(column: 9, row: 19),
                             .wheel(3, column: 2, row: 3), .up, .char("j")]
        for cut in 0...bytes.count {
            var parser = KeyParser()
            let got = parser.feed(Array(bytes[..<cut])) + parser.feed(Array(bytes[cut...]))
            try expect(got == wanted && !parser.waiting, "split at \(cut): \(got)")
        }
        var parser = KeyParser()
        try expect(parser.feed([27]).isEmpty && parser.waiting && parser.flush() == [.escape], "lone escape")
        try expect(!parser.waiting && parser.flush().isEmpty, "escape fires once")
        try expect(parser.feed([27, 27]) == [.escape] && parser.flush() == [.escape], "double escape")
        // The kernel drops input when its queue is full, cutting a sequence short.
        try expect(parser.feed(Array("\u{1B}[<35;1\u{1B}[<32;5;6M".utf8)) == [.hover(column: 4, row: 5)], "resync")
        try expect(parser.feed(Array("\u{1B}[<35;1M\u{1B}[<2;5;6M".utf8)).isEmpty, "malformed or unused")
        try expect(parser.feed(Array("\u{1B}[<0;-9223372036854775808;1M\u{1B}[<0;99999999;1M".utf8)).isEmpty, "absurd cells")
    }

    private static func previewTabs() throws {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b"), c = URL(fileURLWithPath: "/c")
        var tabs = PreviewTabs()
        tabs.follow(a, note: nil)
        tabs.follow(b, note: nil)
        try expect(tabs.tabs.map(\.url) == [b], "an unkept tab is replaced")
        tabs.keep()
        tabs.follow(c, note: nil)
        try expect(tabs.tabs.map(\.url) == [b, c] && tabs.active == 1, "a kept tab stays")
        tabs.follow(b, note: nil)
        try expect(tabs.tabs.count == 2 && tabs.active == 0, "an open file is not opened twice")
        tabs.cycle(-1)
        try expect(tabs.current?.url == c, "tabs wrap")
        tabs.turn(9, pages: 3)
        tabs.scroll(by: -4, limit: 10)
        try expect(tabs.current?.page == 2 && tabs.current?.scroll == 0, "page and scroll stay in range")
        tabs.close(0)
        try expect(tabs.tabs.map(\.url) == [c] && tabs.active == 0, "close before the active tab")
        tabs.close(0)
        try expect(!tabs.isOpen && tabs.current == nil, "closing the last tab closes the panel")
    }

    private static func load(_ url: URL, page: Int = 0, peek: Bool = false) -> PreviewContent {
        final class Box: @unchecked Sendable { var value: PreviewContent? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await FilePreview.load(url, page: page, pixels: 200, peek: peek)
            done.signal()
        }
        done.wait()
        return box.value!
    }

    private static func previewFiles() throws {
        try fixture { root in
            let code = root.appendingPathComponent("a.swift")
            try Data("let x = 1\t// \u{1B}]52;c;aGk=\u{7}\r\nsecond\n".utf8).write(to: code)
            guard case .text(let lines, let truncated) = load(code).body else { return try expect(false, "text") }
            let all = lines.flatMap { $0 }.map(\.text).joined()
            try expect(lines.count == 2 && !truncated, "two lines")
            try expect(!all.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }, "no control bytes: \(all)")
            try expect(lines[0].first == Span(text: "let", ink: .keyword), "keyword")

            let long = root.appendingPathComponent("long.txt")
            try Data(String(repeating: "x\n", count: FilePreview.lineLimit + 5).utf8).write(to: long)
            guard case .text(let capped, true) = load(long).body else { return try expect(false, "capped") }
            try expect(capped.count == FilePreview.lineLimit, "line limit")

            let pipe = root.appendingPathComponent("pipe.txt")
            try expect(mkfifo(pipe.path, 0o600) == 0, "mkfifo")
            let link = root.appendingPathComponent("link.txt")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: code)
            for url in [pipe, link] {
                guard case .note = load(url).body else { return try expect(false, "not read: \(url)") }
                try expect(!FilePreview.openable(url), "not openable: \(url)")
            }

            let image = root.appendingPathComponent("p.png")
            let context = FilePreview.bitmap(width: 40, height: 20)!
            try TerminalGraphics.png(context.makeImage()!)!.write(to: image)
            let shown = load(image)
            guard case .picture = shown.body else { return try expect(false, "image") }

            // A folder swapped for a link after the scan leads nowhere.
            let outside = root.appendingPathComponent("outside"), swapped = root.appendingPathComponent("swapped")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            try Data("secret".utf8).write(to: outside.appendingPathComponent("s.txt"))
            try FileManager.default.createSymbolicLink(at: swapped, withDestinationURL: outside)
            let through = swapped.appendingPathComponent("s.txt")
            guard case .note = load(through).body else { return try expect(false, "not through a link") }
            try expect(!FilePreview.openable(through), "not opened through a link")

            // Older Office formats can carry macros.
            for name in ["a.xls", "a.xlt", "a.doc", "a.ppt", "a.pps", "a.xlsm", "a.docm", "a.ods"] {
                let url = root.appendingPathComponent("office-\(name)")
                try Data("x".utf8).write(to: url)
                try expect(!FilePreview.openable(url), "not opened at once: \(name)")
                try expect(FilePreview.needsConfirmation(url) == ["a.xls", "a.doc", "a.ppt", "a.ods"].contains(name),
                           "opens when confirmed: \(name)")
            }
            for name in ["a.docx", "a.xlsx", "a.pptx"] {
                let url = root.appendingPathComponent("office-\(name)")
                try Data("x".utf8).write(to: url)
                try expect(FilePreview.openable(url), "opens: \(name)")
            }
            try expect(shown.meta.hasSuffix("40 × 20"), shown.meta)

            try expect(FilePreview.openable(image), "images open")
            for name in ["a.swift", "n.md", "d.pdf", "v.mp4", "t.csv"] {
                let url = root.appendingPathComponent("open-\(name)")
                try Data("x".utf8).write(to: url)
                try expect(FilePreview.openable(url), "opens: \(name)")
            }
            let typed = root.appendingPathComponent("m.ts")
            try Data("const a = 1\n".utf8).write(to: typed)
            guard case .text = load(typed).body else { return try expect(false, "TypeScript is text") }
            for name in ["run.command", "run.sh", "run.py", "x.webloc", "tool", "a.jnlp", "a.mobileconfig", "a.ics",
                         "a.html", "a.svg", "a.webarchive", "a.xlsm", "a.app", "a.pkg", "a.dmg", "a.jar"] {
                let url = root.appendingPathComponent(name)
                try Data("x".utf8).write(to: url)
                try expect(!FilePreview.openable(url), "never opened: \(name)")
            }
        }
    }

    private static func agentCommands() throws {
        try fixture { root in
            let manager = FileManager.default
            let home = root.appendingPathComponent("home"), cache = root.appendingPathComponent("cache")
            func write(_ path: String, _ size: Int) throws {
                let url = home.appendingPathComponent(path)
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 1, count: size).write(to: url)
            }
            try write("code/web/package.json", 2)
            try write("code/web/node_modules/a/big.js", 300_000)
            try write("code/loose/node_modules/a.js", 200_000)     // No project beside it.
            try write("code/it's rust/Cargo.toml", 2)
            try write("code/it's rust/target/debug/bin", 400_000)
            try write("code/it's rust/target/CACHEDIR.TAG", 2)
            try write("code/other/Cargo.toml", 2)
            try write("code/other/target/src/main.rs", 200_000)      // Not Cargo's: no mark.
            try write("code/py/pyproject.toml", 2)
            try write("code/py/.venv/pyvenv.cfg", 2)
            try write("code/py/.venv/src/local/.git/x", 200_000)     // An editable checkout.
            try write("Library/Caches/JetBrains/IDE/LocalHistory/h", 200_000)
            try write("code/swift/Package.swift", 2)
            try write("code/swift/.build/checkouts/x/.git/HEAD", 200_000)   // May hold local edits.
            try write("code/odd/Cargo.toml", 2)
            try write("code/odd/target/.rustc_info.json", 2)
            try write("code/odd/target/src/main.rs", 200_000)
            try write("code/nb/pyproject.toml", 2)
            try write("code/nb/.venv/pyvenv.cfg", 2)
            try write("code/nb/.venv/analysis.ipynb", 200_000)
            try write(".vscode/x/package.json", 2)
            try write(".vscode/x/node_modules/a.js", 200_000)      // An installed extension.
            try write("Library/Caches/some.app/blob", 250_000)
            try write("Library/Caches/com.apple.thing/blob", 250_000)
            try write("Downloads/Tool.dmg", 150_000)
            try write("notes/old.mov", 500_000)
            var past = [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
            utimes(home.appendingPathComponent("notes/old.mov").path, &past)

            var output = [String](), errors = [String]()
            var context = AgentCommand.Context()
            context.home = home.path
            context.cache = cache
            context.directory = home.path
            context.environment = [:]
            context.elsewhere = Elsewhere()
            context.now = Date().addingTimeInterval(2 * 86400)
            // No processes use anything until a test says so; git is real.
            let using = root.appendingPathComponent("using")
            func quiet(_ lsof: String) -> Runner {
                { arguments, seconds in
                    switch arguments[0] {
                    case "lsof": (0, (try? String(contentsOf: using, encoding: .utf8)) ?? lsof)
                    case "ps": (0, "1 /sbin/launchd\n")
                    case "xcrun": (0, #"{"devices":{"iOS":[{"name":"Old phone","udid":"A-1","dataPathSize":5,"isAvailable":false},{"name":"New phone","udid":"B-2","dataPathSize":9,"lastUsedAt":"2026-01-02T00:00:00Z","isAvailable":true}]}}"#)
                    default: Tool.run(arguments, seconds)
                    }
                }
            }
            context.run = quiet("p1\nfcwd\nn/\n")
            context.out = { output.append($0) }
            context.error = { errors.append($0) }
            func json(_ arguments: [String], exit: Int32 = 0) throws -> [String: Any] {
                output = []
                let status = AgentCommand.run(arguments + ["--json"], context)
                try expect(status == exit, "\(arguments): \(status) \(errors)")
                return try JSONSerialization.jsonObject(with: Data(output.joined().utf8)) as! [String: Any]
            }
            func entries(_ report: [String: Any]) -> [[String: Any]] { report["entries"] as! [[String: Any]] }
            func paths(_ report: [String: Any]) -> [String] {
                entries(report).map { String(($0["path"] as! String).dropFirst(home.path.count + 1)) }
            }
            let before = try manager.subpathsOfDirectory(atPath: home.path).sorted()

            let reclaim = try json(["reclaim", "--min", "100k"])
            try expect(Set(paths(reclaim)) == ["code/web/node_modules", "code/it's rust/target", "code/py/.venv",
                                                "Library/Caches/some.app", "Library/Caches/JetBrains",
                                                "Downloads/Tool.dmg", "code/swift/.build", "code/odd/target",
                                                "code/nb/.venv"],
                       "candidates: \(paths(reclaim))")
            func entry(_ path: String) -> [String: Any] { entries(reclaim)[paths(reclaim).firstIndex(of: path)!] }
            try expect(entry("code/it's rust/target")["command"] as? String
                       == "rm -rf -- '\(home.path)/code/it'\\''s rust/target'", "removes what was measured")
            for path in ["code/py/.venv", "Library/Caches/JetBrains", "Downloads/Tool.dmg", "code/swift/.build",
                         "code/odd/target", "code/nb/.venv"] {
                try expect(entry(path)["command"] == nil && entry(path)["safety"] as? String == "review",
                           "left to a person: \(path)")
            }
            try expect(entry("Library/Caches/some.app")["safety"] as? String == "review", "app caches too")

            // A project swapped for a link after the scan gets no command.
            let web = home.appendingPathComponent("code/web"), moved = home.appendingPathComponent("code/moved")
            _ = try json(["scan", "code"])
            try manager.moveItem(at: web, to: moved)
            try manager.createSymbolicLink(at: web, withDestinationURL: moved)
            try expect(try !paths(json(["reclaim", "code", "--min", "100k"])).contains("code/web/node_modules"),
                       "scanned again")
            try manager.removeItem(at: web)
            try manager.moveItem(at: moved, to: web)

            // Unread contents get no command.
            let shut = web.appendingPathComponent("node_modules/a")
            chmod(shut.path, 0)
            let unread = try json(["reclaim", "code/web", "--min", "0"], exit: 4)
            chmod(shut.path, 0o755)
            try expect(entries(unread).allSatisfy { $0["command"] == nil }, "partial: \(entries(unread))")

            // What is in use, or was just changed, gets no command.
            let web2 = web.path
            for lsof in ["p9\nfcwd\nn\(web2)\n", "p9\nf3\nn\(web2)/node_modules/a/big.js\n"] {
                try lsof.write(to: using, atomically: true, encoding: .utf8)
                let row = entries(try json(["reclaim", "code/web", "--min", "0"]))[0]
                try expect(row["command"] == nil && row["safety"] as? String == "review"
                           && row["inUse"] as? Bool == true, "in use: \(row)")
            }
            try manager.removeItem(at: using)
            final class Count: @unchecked Sendable { var listings = 0 }
            let count = Count(), usual = context.run
            context.run = { arguments, seconds in
                guard arguments[0] == "lsof" else { return usual(arguments, seconds) }
                count.listings += 1
                return count.listings == 1 ? (0, "p1\nfcwd\nn/\n")
                    : (0, "p9\nf3\nn\(web2)/node_modules/a/big.js\nf4\nn\(home.path)/code/it's rust/target/debug/bin\n")
            }
            let late = try json(["reclaim", "--min", "100k", "--safety", "rebuildable", "--limit", "1"])
            try expect(entries(late).isEmpty && (late["totals"] as? [String: Int])?.isEmpty == true,
                       "nothing opened meanwhile is offered: \(late)")
            context.run = usual
            context.now = Date()
            let fresh = entries(try json(["reclaim", "code/web", "--min", "0"]))[0]
            try expect(fresh["command"] == nil && fresh["inUse"] as? Bool == false && fresh["lastModified"] != nil,
                       "just changed: \(fresh)")
            context.now = Date().addingTimeInterval(5 * 86400)

            let safe = try json(["reclaim", "--min", "100k", "--safety", "rebuildable"])
            try expect(paths(safe).count == 2 && (safe["totals"] as? [String: Int])?.keys.sorted() == ["rebuildable"],
                       "by safety: \(paths(safe))")
            try expect(Set(paths(try json(["reclaim", "--min", "100k", "--category", "cargo"])))
                       == ["code/it's rust/target", "code/odd/target"],
                       "by category")

            // Profiles, simulators, temporary leftovers and merged worktrees.
            try write("extra/Library/Caches/tool/profile/Default/Cookies", 200_000)
            try write("extra/Library/Developer/CoreSimulator/Devices/A-1/data", 200_000)
            try write("extra/Library/Developer/CoreSimulator/Devices/B-2/data", 2)
            try write("extra/tmp/old/blob", 200_000)
            try write("extra/tmp/mirror/x.git/HEAD", 200_000)
            try manager.createDirectory(at: home.appendingPathComponent("extra/tmp/mirror/x.git/objects"),
                                        withIntermediateDirectories: true)
            try manager.createDirectory(at: home.appendingPathComponent("extra/tmp/mirror/x.git/refs"),
                                        withIntermediateDirectories: true)
            try write(#"extra/tmp/odd é\slash/blob"#, 200_000)
            try write("extra/repo/file", 2)
            let extra = home.appendingPathComponent("extra"), repo = extra.appendingPathComponent("repo").path
            for step in [["init", "-q", "-b", "main"], ["add", "file"],
                         ["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false",
                          "commit", "-q", "-m", "one"],
                         ["worktree", "add", "-q", "-b", "done", extra.path + "/done"]] {
                try expect(Tool.run(["git", "-C", repo] + step, 20)?.status == 0, "git \(step)")
            }
            try write("extra/done/big", 200_000)
            context.home = extra.path
            context.elsewhere = Elsewhere(temporary: [extra.path + "/tmp"])
            let more = try json(["reclaim", "extra", "--min", "100k"])
            func row(_ end: String) throws -> [String: Any] {
                guard let found = entries(more).first(where: { ($0["path"] as! String).hasSuffix(end) }) else {
                    throw TestError("no \(end) in \(paths(more))")
                }
                return found
            }
            try expect(try row("Caches/tool")["command"] == nil, "a profile")
            let devices = try row("CoreSimulator/Devices")
            try expect((devices["advice"] as! String).contains("would free about 5 B (1 unavailable)")
                       && (devices["devices"] as! [[String: Any]]).first?["name"] as? String == "New phone", "devices")
            try expect(try row("tmp/old")["safety"] as? String == "review", "leftover")
            try expect(try row("tmp/mirror")["command"] == nil, "a bare repository")
            // Held open for real: lsof writes this name with a doubled backslash.
            let odd = extra.appendingPathComponent(#"tmp/odd é\slash/blob"#)
            let held = open(odd.path, O_RDONLY)
            // Another process than this one, whose own files are left out.
            let seen = Activity.now(Tool.run, own: 1)
            close(held)
            try expect(seen?.use(of: odd.deletingLastPathComponent().path, project: nil) != nil, "odd name in use")
            try expect(Activity.now({ _, _ in (1, "p1\nn/x\n") }) == nil, "a failed listing is unknown")
            try expect(Tool.run(["sh", "-c", "exec >&-; sleep 5"], 0.2) == nil, "bounded after its output")
            try expect((try row("extra/done")["command"] as? String)?
                .contains("worktree remove -- ") == true, "merged worktree \(try row("extra/done"))")
            try manager.createSymbolicLink(atPath: extra.appendingPathComponent("tmp/old/to").path,
                                           withDestinationPath: "blob")
            try manager.createDirectory(at: extra.appendingPathComponent("tmp/twin"), withIntermediateDirectories: false)
            try manager.linkItem(at: extra.appendingPathComponent("tmp/old/blob"),
                                 to: extra.appendingPathComponent("tmp/twin/blob"))
            let counted = entries(try json(["reclaim", "extra", "--logical", "--min", "100k"]))
                .filter { ($0["path"] as! String).contains("/tmp/old") || ($0["path"] as! String).contains("/tmp/twin") }
            try expect(counted.count == 1 && counted[0]["bytes"] as? Int == 200_000, "once, and no link: \(counted)")

            // Swapped after it was looked through.
            var candidate = Candidate(id: 0, path: extra.path + "/tmp/twin", category: "", safety: .rebuildable,
                                      command: "rm", advice: "", mark: FileMark(extra.appendingPathComponent("tmp/twin")))
            var unused = Set<[UInt64]>()
            let looked = Reclaim.inspect(candidate.path, project: nil, worktree: false, &unused)
            (candidate.modified, candidate.whole) = (looked.modified, looked.whole)
            var deep = candidate
            candidate.confirm(Activity())
            try expect(candidate.command != nil, "unchanged")
            var grown = candidate
            grown.whole.logical -= 1   // As if it had been smaller when measured.
            grown.confirm(Activity())
            try expect(grown.command == nil, "size changed, dates not")
            var opened = candidate
            opened.confirm(Activity(open: [candidate.path + "/x"]))
            try expect(opened.command == nil && opened.inUse == true, "opened meanwhile")
            try write("extra/tmp/twin/sub/repo/.git/HEAD", 2)   // Deep inside, the folder itself unchanged since.
            deep.mark = FileMark(extra.appendingPathComponent("tmp/twin"))
            var older = [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
            utimes(extra.appendingPathComponent("tmp/twin/sub/repo/.git/HEAD").path, &older)
            deep.confirm(Activity())
            try expect(deep.command == nil, "changed deeper down")
            try manager.removeItem(at: extra.appendingPathComponent("tmp/twin"))
            try manager.createDirectory(at: extra.appendingPathComponent("tmp/twin"), withIntermediateDirectories: false)
            candidate.confirm(Activity())
            try expect(candidate.command == nil && candidate.safety == .review, "swapped")
            for (status, merged) in [(1, true), (128, false)] as [(Int32, Bool)] {
                let answer = Worktree.merged(extra.path + "/done", { arguments, _ in
                    (arguments.contains("refs/remotes/origin/HEAD") ? status : 0, "") })
                try expect((answer != nil) == merged, "a failed lookup is not a missing branch: \(status)")
            }
            try manager.removeItem(at: extra)
            context.home = home.path
            context.elsewhere = Elsewhere()

            // A link counted outside a saved part means that part is scanned again.
            try write("pair/a/movie", 120_000)
            try manager.createDirectory(at: home.appendingPathComponent("pair/b"), withIntermediateDirectories: true)
            try manager.linkItem(at: home.appendingPathComponent("pair/a/movie"),
                                 to: home.appendingPathComponent("pair/b/other"))
            _ = try json(["scan", "pair"])
            for side in ["a", "b"] {
                let part = try json(["files", "pair/\(side)", "--logical"])
                try expect(part["totalBytes"] as? Int == 120_000, "\(side): \(part)")
            }
            try manager.removeItem(at: home.appendingPathComponent("pair"))

            let scan = try json(["scan", "--depth", "2", "--limit", "2"])
            try expect(entries(scan).count == 2 && entries(scan)[0]["children"] != nil, "two levels")
            try expect(scan["ageSeconds"] != nil && scan["partial"] as? Bool == false, "complete")

            // A folder inside a saved scan is answered from it.
            try Data(repeating: 1, count: 900_000).write(to: home.appendingPathComponent("code/later.bin"))
            try expect(try paths(json(["files", "code", "--limit", "1"])) != ["code/later.bin"], "saved scan")
            try expect(try paths(json(["files", "code", "--limit", "1", "--fresh"])) == ["code/later.bin"], "fresh")
            try manager.removeItem(at: home.appendingPathComponent("code/later.bin"))
            try expect(try !paths(json(["files", "code"])).contains("code/later.bin"), "a removed file is dropped")

            try expect(try paths(json(["files", "--older-than", "30"])) == ["notes/old.mov"], "age")
            try expect(try paths(json(["files", "--name", "*.DMG"])) == ["Downloads/Tool.dmg"], "name")

            output = []
            try expect(AgentCommand.run(["reclaim", "--min", "100k"], context) == 0, "text")
            try expect(output.joined().contains("Nothing was removed."), "says so")
            try expect(!output.joined().split(separator: "\n").contains { $0.contains("$ ") && $0.contains("#") },
                       "nothing follows a command")
            output = []
            try expect(AgentCommand.run(["show", "notes/old.mov"], context) == 0, "show outside Rex")
            try expect(output.joined().contains("--select old.mov"), output.joined())
            try write("odd\nname", 10)
            output = []
            try expect(AgentCommand.run(["show", "odd\nname"], context) == 1 && output.isEmpty, "no raw controls")
            try expect(AgentCommand.run(["show", "odd\nname", "--json"], context) == 0, "as JSON")
            _ = try JSONSerialization.jsonObject(with: Data(output.joined().utf8))
            try manager.removeItem(at: home.appendingPathComponent("odd\nname"))
            try expect(AgentCommand.run(["scan", "--bogus"], context) == 2, "usage")
            try expect(AgentCommand.run(["scan", "nowhere"], context) == 1, "no folder")
            try expect(AgentCommand.run(["files", "--min", "lots"], context) == 2, "bad size")
            try expect(AgentOptions.bytes("1.5GB") == 1_500_000_000 && AgentOptions.bytes("-1") == nil, "sizes")
            try expect(try manager.subpathsOfDirectory(atPath: home.path).sorted() == before, "nothing changed")
        }
    }

    private static func previewHelper() throws {
        try fixture { root in
            let text = root.appendingPathComponent("a.swift"), picture = root.appendingPathComponent("p.png")
            try Data("let a = 1\n".utf8).write(to: text)
            try TerminalGraphics.png(FilePreview.bitmap(width: 40, height: 20)!.makeImage()!)!.write(to: picture)
            let own = URL(fileURLWithPath: CommandLine.arguments[0])
            func wait(_ job: PreviewProcess) -> PreviewResult? {
                for _ in 0..<1000 where job.finished == nil { usleep(10_000) }
                return job.finished
            }
            let request = PreviewRequest(url: text, page: 0, pixels: 200, peek: false)
            guard case .text(let lines, _)? = wait(PreviewProcess(request, executable: own))?.content.body
            else { return try expect(false, "text from the helper") }
            try expect(lines.count == 1 && lines[0].contains { $0.ink == .keyword }, "highlighted")
            let drawn = wait(PreviewProcess(PreviewRequest(url: picture, page: 0, pixels: 200, peek: false),
                                            executable: own))
            guard case .picture(let shown)? = drawn?.content.body else { return try expect(false, "picture") }
            try expect(shown.image.width == 40 && drawn?.png != nil, "picture and its bytes")

            let stuck = root.appendingPathComponent("stuck.sh")
            try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: stuck)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.path)
            let slow = PreviewProcess(request, executable: stuck, limit: 0.3)
            guard case .note(let note)? = wait(slow)?.content.body else { return try expect(false, "a note") }
            try expect(note.contains("too long") && !slow.running, note)
            let dropped = PreviewProcess(request, executable: stuck)
            dropped.cancel()
            for _ in 0..<500 where dropped.running { usleep(10_000) }
            try expect(!dropped.running, "cancel kills")
        }
    }

    private static func previewScreen() throws {
        setlocale(LC_CTYPE, "en_US.UTF-8")   // As terminal mode does, for wcwidth.
        let root = Script(1, [("big\u{1B}[2J.txt", file(11, 80, 40000)), ("small", file(12, 8, 100))])
        var state = TerminalState(tree: run(root))
        state.followSelection()
        let text = PreviewContent(meta: "Text · 1 KB",
                                  body: .text((1...100).map { [Span(text: "line \($0) 漢字" + String(repeating: "漢", count: $0),
                                                                     ink: .string)] }, truncated: false))
        let picture = PreviewContent(meta: "PNG", body: .picture(PreviewPicture(
            image: FilePreview.bitmap(width: 400, height: 200)!.makeImage()!)))
        func plain(_ line: String) -> String {
            line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        }
        for content in [text, picture, PreviewContent(meta: "x", body: .note("A note"))] {
            for (width, height) in [(160, 40), (72, 12), (60, 20), (10, 6), (0, 0)] {
                for graphics in [false, true] {
                    let view = PreviewView(tabs: state.preview, content: content, graphics: graphics)
                    let screen = TerminalScreen(&state, width: width, height: height, palette: TerminalPalette(),
                                                preview: view)
                    try expect(screen.lines.count <= height, "fits height")
                    for line in screen.lines {
                        try expect(!plain(line).contains("\u{1B}"), "no injected escapes")
                        try expect(TerminalText.width(plain(line)) <= width || width < 20, "\(width): \(plain(line))")
                    }
                    if let place = screen.picture {
                        try expect(graphics && place.column + place.columns <= width
                                   && place.row + place.rows <= height - 2, "picture inside the panel")
                    }
                }
            }
        }
        var many = PreviewTabs()
        for n in 0..<12 {
            many.follow(URL(fileURLWithPath: "/a-rather-long-name-\(n).txt"), note: nil)
            many.keep()
        }
        for width in 8...140 {
            let panel = PreviewPanel(PreviewView(tabs: many, content: text), width: width, height: 10,
                                     palette: TerminalPalette())
            for line in panel.lines {
                try expect(TerminalText.width(plain(line)) == width, "panel \(width): \(plain(line))")
            }
        }
        let screen = TerminalScreen(&state, width: 160, height: 40, palette: TerminalPalette(),
                                    preview: PreviewView(tabs: state.preview, content: text))
        try expect(screen.layout.chart == nil && screen.maxScroll > 0, "panel replaces the chart")
        let column = screen.layout.panel!.column
        let close = screen.layout.panel!.hits[0].close
        try expect(screen.layout.target(column: column + 1, row: 2) == .tab(0), "tab")
        try expect(screen.layout.target(column: column + close, row: 2) == .closeTab(0), "close")
        try expect(screen.layout.target(column: column + 1, row: 10) == .preview, "body")
        try expect(screen.layout.target(column: 1, row: 2) == .row(state.ids[0]), "list stays")
        let narrow = TerminalScreen(&state, width: 60, height: 20, palette: TerminalPalette(),
                                    preview: PreviewView(tabs: state.preview, content: text))
        try expect(narrow.layout.panel!.column == 0 && narrow.layout.rows.isEmpty, "narrow shows only the panel")
    }

    private static func peeking() throws {
        setlocale(LC_CTYPE, "en_US.UTF-8")
        let root = Script(1, [("a.txt", file(11, 80, 40000)), ("b.txt", file(12, 8, 100))])
        var state = TerminalState(tree: run(root))
        try expect(state.peek(width: 200, height: 60)?.lastPathComponent == "a.txt", "tall terminals peek")
        try expect(state.peek(width: 200, height: 30) == nil && state.peek(width: 80, height: 60) == nil, "no room")
        var tabs = PreviewTabs()
        tabs.follow(state.peek(width: 200, height: 60)!, note: nil)
        let picture = PreviewContent(meta: "PNG", body: .picture(PreviewPicture(
            image: FilePreview.bitmap(width: 400, height: 200)!.makeImage()!)))
        let screen = TerminalScreen(&state, width: 200, height: 60, palette: TerminalPalette(),
                                    preview: PreviewView(tabs: tabs, content: picture, graphics: true, inline: true))
        let column = screen.layout.listColumn
        try expect(screen.layout.chart != nil && screen.layout.panel?.column == column, "chart and file together")
        try expect(screen.layout.target(column: column + 2, row: 3) == .row(state.ids[1]), "list above")
        try expect(screen.layout.target(column: column + 2, row: 20) == .preview, "file below")
        let place = screen.picture!
        try expect(place.column == column && place.row > 4 && place.row + place.rows <= 58, "picture under the list")
        for line in screen.lines {
            let plain = line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            try expect(TerminalText.width(plain) <= 200 && !plain.contains("×"), "fits, nothing to close: \(plain)")
        }
        let footer = screen.lines.last!.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        try expect(footer.contains("space preview"), "the panel's keys wait for the panel")
        state.followSelection()
        try expect(state.peek(width: 200, height: 60) == nil, "an open preview takes over")
    }

    private static func smoothChart() throws {
        let root = Script(1, [("a", file(11, 80, 40000)), ("b", file(12, 8, 100))])
        var state = TerminalState(tree: run(root))
        let screen = TerminalScreen(&state, width: 120, height: 40, palette: TerminalPalette(), smooth: CellSize())
        let (spec, chart) = screen.smooth!
        try expect(screen.lines[10].hasPrefix(String(repeating: " ", count: spec.columns)), "no blocks under the picture")
        let image = spec.image(chart)!
        try expect(image.width <= ChartPicture.longest && image.height <= ChartPicture.longest
                   && image.width == image.height * spec.columns * 8 / (spec.rows * 16), "keeps the cells' shape")
        let again = TerminalScreen(&state, width: 120, height: 40, palette: TerminalPalette(), smooth: CellSize())
        try expect(again.smooth!.0 == spec, "an unchanged chart is not sent again")
        state.move(1)
        let moved = TerminalScreen(&state, width: 120, height: 40, palette: TerminalPalette(), smooth: CellSize())
        try expect(moved.smooth!.0 != spec, "the highlight follows the selection")
    }

    private static func heldBack() throws {
        try fixture { folder in
            func make(_ name: String) throws -> URL {
                let url = folder.appendingPathComponent(name)
                try Data("x".utf8).write(to: url)
                return url
            }
            let local = try make("local.txt"), fetched = try make("fetched.txt"), large = try make("large.tif")
            let locked = try make("locked.txt"), hidden = try make("hidden.txt")
            let mark = "0081;0;Browser;"
            for url in [fetched, hidden] {
                try expect(setxattr(url.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0) == 0, "marked")
            }
            try expect(truncate(large.path, FilePreview.peekLimit + 1) == 0, "grown")
            try expect(chmod(locked.path, 0) == 0, "locked")
            let deny = Process()
            deny.executableURL = URL(fileURLWithPath: "/bin/chmod")
            deny.arguments = ["+a", "everyone deny readextattr", hidden.path]
            try deny.run()
            deny.waitUntilExit()
            try expect(FilePreview.held(local) == nil, "a local file shows by itself")
            try expect(FilePreview.held(fetched)?.hasPrefix("Downloaded") == true, "a download waits")
            try expect(FilePreview.held(large)?.hasPrefix("Large") == true, "a huge file waits")
            try expect(FilePreview.held(locked) != nil, "unreadable waits")
            try expect(FilePreview.held(hidden) != nil, "a mark that cannot be read waits")
            guard case .note = load(fetched, peek: true).body, case .text = load(fetched).body else {
                return try expect(false, "the loader checks too")
            }
        }
    }

    private static func graphicsReply() throws {
        let bytes = Array("\u{1B}_Gi=31;OK\u{1B}\\q".utf8)
        for cut in 0...bytes.count {
            var parser = KeyParser()
            let got = parser.feed(Array(bytes[..<cut])) + parser.feed(Array(bytes[cut...]))
            try expect(got == [.graphics, .char("q")], "split at \(cut): \(got)")
        }
        for cut in 2..<bytes.count - 1 {   // A pause partway through the reply.
            var slow = KeyParser()
            var got = slow.feed(Array(bytes[..<cut]))
            got += slow.flush()
            got += slow.flush()
            got += slow.feed(Array(bytes[cut...]))
            try expect(got == [.graphics, .char("q")], "paused at \(cut): \(got)")
        }
        var alt = KeyParser()
        try expect(alt.feed(Array("\u{1B}_q".utf8)) == [.escape, .char("_"), .char("q")], "Alt underscore")
        try expect(alt.feed(Array("\u{1B}_Gi=\u{1B}[A".utf8)) == [.up], "a lost reply gives way")
        var parser = KeyParser()
        try expect(parser.feed(Array("\u{1B}_Gi=31;EINVAL:no\u{1B}\\".utf8)).isEmpty, "an error is not support")
        let sent = TerminalGraphics.transmit(Data(repeating: 1, count: 9000), id: 7)
        try expect(sent.components(separatedBy: "\u{1B}_G").count == 4 && sent.contains("m=0;"), "chunked")
    }

    private static func hostileInput() throws {
        setlocale(LC_CTYPE, "en_US.UTF-8")
        // However slowly or long a reply runs, none of it is typed.
        var parser = KeyParser()
        _ = parser.feed(Array("\u{1B}_Gi=31;".utf8))
        for _ in 0..<200 { try expect(parser.flush().isEmpty, "waits") }
        try expect(parser.feed(Array("OK\u{1B}\\".utf8)) == [.graphics], "a slow reply")
        for split in 1...2 {
            let reply = Array("\u{1B}_Gi=31;OK\u{1B}\\".utf8)
            var slow = KeyParser()
            var got = slow.feed(Array(reply[..<split]))
            for _ in 0..<200 { got += slow.flush() }
            got += slow.feed(Array(reply[split...]))
            try expect(!got.contains { if case .char = $0 { true } else { false } }, "paused at \(split): \(got)")
        }
        var long = KeyParser()
        let flood = [UInt8](repeating: UInt8(ascii: "O"), count: 100_000)
        try expect(long.feed(Array("\u{1B}_Gi=31;EINVAL:".utf8) + flood).isEmpty && long.held <= KeyParser.longest,
                   "bounded reply")
        try expect(long.feed(Array("\u{1B}\\q".utf8)) == [.char("q")], "and then keys again")
        var endless = KeyParser()
        let digits = [UInt8](repeating: UInt8(ascii: "1"), count: 100_000)
        try expect(endless.feed(Array("\u{1B}[".utf8) + digits).isEmpty && endless.held <= KeyParser.longest,
                   "bounded sequence")
        try expect(endless.feed(Array("~q".utf8)) == [.char("q")], "an overlong sequence is dropped")
        // A pause after any byte of the reply, while the answer is awaited.
        func report(_ number: Int) -> [UInt8] { Array("\u{1B}[\(number / 8 % 4 + 1);\(number % 8 + 2)R".utf8) }
        let answer = Array("\u{1B}_Gi=31;OK\u{1B}\\".utf8) + report(1)
        for split in 1..<answer.count {
            var waiting = KeyParser()
            _ = waiting.ask()
            var got = waiting.feed(Array(answer[..<split]))
            for _ in 0..<200 { got += waiting.flush() }
            got += waiting.feed(Array(answer[split...]))
            try expect(got == [.graphics] && !waiting.owed, "awaited, paused at \(split): \(got)")
        }
        // A reply cut short: the stall asks again, and that answer frees the keys.
        for asked in [true, false] {
            for cut in ["\u{1B}_", "\u{1B}_G", "\u{1B}_Gi=31;OK", "\u{1B}_Gi=31;EINVAL:", "\u{1B}_Gi=31;OK\u{1B}",
                        "\u{1B}[", "\u{1B}[1;"] {
                var short = KeyParser()
                if asked { _ = short.ask() }
                _ = short.feed(Array(cut.utf8))
                for _ in 0..<KeyParser.patience { try expect(short.flush().isEmpty, "waits") }
                try expect(short.takeProbe() != nil && short.takeProbe() == nil, "asks once: \(cut.dropFirst())")
                let got = short.feed(report(asked ? 2 : 1)) + short.feed(Array("q".utf8))
                try expect(got == [.char("q")] && !short.owed, "after \(cut.dropFirst()): \(got)")
                try expect(short.feed([27]) + short.flush() == [.escape], "Escape is prompt again")
            }
        }
        var pressed = KeyParser()
        _ = pressed.ask()
        _ = pressed.feed([27])
        for _ in 0..<KeyParser.patience { _ = pressed.flush() }
        // Held while an answer is owed, then dropped: it may be a reply cut off.
        try expect(pressed.takeProbe() != nil && pressed.feed(report(2)).isEmpty && !pressed.owed, "not acted on")
        try expect(pressed.feed([27]) + pressed.flush() == [.escape], "and the next press works")
        // A cursor report cut off after its ESC, then a key: the key alone.
        var cut = KeyParser()
        _ = cut.ask()
        _ = cut.feed([27])
        _ = cut.flush()
        try expect(cut.feed(Array("j".utf8)) == [.char("j")], "no invented Escape")
        // Unanswered questions are asked ever more slowly, and never share a place soon.
        var quiet = KeyParser()
        var places = [quiet.ask()]
        _ = quiet.feed(Array("\u{1B}[".utf8))
        var waits = 0
        while places.count < 12 {
            _ = quiet.flush()
            waits += 1
            if let query = quiet.takeProbe() { places.append(query) }
        }
        try expect(Set(places).count == 12 && waits > 11 * KeyParser.patience * 8, "spaced out: \(waits)")
        // The first answer arrives after a second question: that one is still owed.
        for split in 1..<report(2).count {
            var both = KeyParser()
            _ = both.ask()
            _ = both.feed(Array(report(1)[..<1]))
            for _ in 0..<KeyParser.patience { _ = both.flush() }
            try expect(both.takeProbe() != nil, "asked again")
            var got = both.feed(Array(report(1)[1...]) + Array(report(2)[..<split]))
            for _ in 0..<KeyParser.patience - 1 { got += both.flush() }
            got += both.feed(Array(report(2)[split...]))
            try expect(got.isEmpty && !both.owed, "second answer paused at \(split): \(got)")
        }
        var other = KeyParser()
        try expect(other.feed(Array("\u{1B}_Gi=5,p=1;OK\u{1B}\\".utf8)).isEmpty, "any framed reply is swallowed")
        var lost = KeyParser()
        try expect(lost.feed(Array("\u{1B}_Gi=\u{3}".utf8)) == [.char("\u{3}")], "Control-C gets out")

        try expect(TerminalText.quoted("/a/b.txt") == "/a/b.txt", "plain stays plain")
        try expect(TerminalText.quoted("/a/my file; x") == "'/a/my file; x'", "quoted")
        try expect(TerminalText.quoted("/a/it's $(x)") == "'/a/it'\\''s $(x)'", "quote inside")
        try expect(TerminalText.quoted("/a/'\u{301};x") == "'/a/'\\''\u{301};x'", "quote under an accent")
        try expect(TerminalText.width("❤️1️⃣") == 4, "emoji form is wide")

        let root = Script(1, [("a.txt", file(11, 80, 40000)), ("❤️❤️❤️❤️❤️❤️❤️❤️.txt", file(12, 8, 100))])
        for width in [0, 1, 2, 3, 10, 17, 25] {
            var state = TerminalState(tree: run(root))
            state.followSelection()
            let view = PreviewView(tabs: state.preview, content: PreviewContent(meta: "m", body: .note("n")))
            for shown in [view, nil] {
                let screen = TerminalScreen(&state, width: width, height: 12, palette: TerminalPalette(), preview: shown)
                for line in screen.lines.dropFirst(2).dropLast(2) {
                    let plain = line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                    try expect(TerminalText.width(plain) <= width, "width \(width): \(plain)")
                }
            }
        }
    }

    private static func highlighting() throws {
        let lines = ["/* open", "still */ let a = \"q\\\"x\" // end", "n = 0x1F", "\"unterminated \\"]
        for ext in ["swift", "py", "sql", "md", "json", "html", "zzz"] {
            let result = Syntax(extension: ext, name: "f").highlight(lines)
            try expect(result.map { $0.map(\.text).joined() } == lines, "\(ext) lost text")
        }
        // Numerals that are not hex digits once never let the scan move on.
        let numerals = ["x = ²", "١٢", "1️⃣ 2", "½+Ⅻ"]
        try expect(Syntax(extension: "swift", name: "f").highlight(numerals).map { $0.map(\.text).joined() }
                   == numerals, "numerals")
        let swift = Syntax(extension: "swift", name: "f").highlight(lines)
        try expect(swift[1][0] == Span(text: "still */", ink: .comment), "block comment carries over")
    }

    private static func terminalHover() throws {
        let child = Script(2, [("big", file(11, 80, 40000)), ("crumb", file(15, 0, 1))])
        let root = Script(1, [("dir", folder(2)), ("mid", folder(3)), ("small", file(12, 8, 100))],
                          ["dir": child, "mid": Script(3, [("inner", file(13, 40, 9000))])])
        var state = TerminalState(tree: run(root))
        let palette = TerminalPalette()
        func screen(_ pointer: (column: Int, row: Int)?, status: String? = nil) -> TerminalScreen {
            TerminalScreen(&state, width: 120, height: 40, palette: palette, status: status, pointer: pointer)
        }
        func plain(_ line: String) -> String {
            line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        }
        let idle = screen(nil)
        let tree = state.tree
        try expect(idle.hover == nil && screen((0, 0)).lines == idle.lines, "nothing under the header")

        // Every cell: the frame drawn there reports the target that a click would get.
        var kinds = Set<String>()
        for row in 0..<40 {
            for column in stride(from: 0, to: 120, by: 3) {
                guard let target = idle.layout.target(column: column, row: row) else { continue }
                let over = screen((column, row))
                try expect(over.hover == target && over.lines.count == idle.lines.count, "target \(column),\(row)")
                try expect(state.cursor == 0 && state.picked == nil && state.navigation.current == 0, "hover selects nothing")
                switch target {
                case .slice(let sector) where !sector.grouped:
                    kinds.insert("slice \(sector.level)")
                    try expect(plain(over.lines[38]).contains(tree.items[sector.id].name), "slice detail")
                    try expect(over.lines != idle.lines, "slice shows")
                case .slice: kinds.insert("grouped")
                case .row(let id):
                    kinds.insert("row")
                    try expect(plain(over.lines[38]).hasPrefix(tree.items[id].name), "row detail")
                case .hole:
                    kinds.insert("hole")
                    try expect(over.lines == idle.lines, "nowhere to go back to")
                case .tab, .closeTab, .preview: try expect(false, "no preview is open")
                }
            }
        }
        try expect(kinds.isSuperset(of: ["slice 0", "slice 1", "row", "hole"]), "covered \(kinds)")

        // A status message survives hover and returns afterwards.
        let list = idle.layout.listColumn + 4
        try expect(!plain(screen((list, 3), status: "Shown").lines[38]).contains("Shown"), "hover first")
        try expect(plain(screen(nil, status: "Shown").lines[38]).hasPrefix("Shown"), "status returns")

        // One click on a folder's row opens it. A file's row is only selected.
        let file = state.ids.firstIndex { tree.items[$0].kind == .file }!
        state.click(screen((list, TerminalLayout.top + file)).hover!)
        try expect(state.cursor == file && state.navigation.current == 0, "file row selects")
        state.click(screen((list, TerminalLayout.top + 1)).hover!)
        try expect(state.navigation.current == tree.items[0].children[1], "folder row opens")

        // The same resting pointer now previews the new folder, and the hole goes back.
        try expect(screen((list, TerminalLayout.top)).hover == .row(state.ids[0]), "no stale target")
        let middle = (column: idle.layout.chart!.columns / 2, row: TerminalLayout.top + idle.layout.chart!.rows / 2)
        let hole = screen(middle)
        try expect(hole.hover == .hole && hole.lines.contains { plain($0).contains("click to go back") }, "hole")
        state.click(.hole)
        try expect(state.navigation.current == 0, "back")

        // A nested file's slice is selected in place, with its share shown.
        let sectors = idle.layout.chart!.rings.sectors
        let nested = sectors.first { $0.level == 1 && !$0.grouped && tree.items[$0.id].kind == .file }!
        state.click(.slice(nested))
        try expect(state.navigation.current == 0 && state.picked == nested.id, "file slice selects")
        let share = ByteText.share(tree.items[nested.id].usage.allocated, of: tree.items[0].usage.allocated)
        let middleRow = TerminalLayout.top + idle.layout.chart!.rows / 2
        try expect(plain(screen(nil).lines[middleRow + 1]).contains(share), "share in the middle")
        // Gray slices open the folder they belong to, unless it is already open.
        func gray(_ id: Int) -> TerminalTarget {
            .slice(Sector(id: id, branch: id, rank: -1, level: 1, start: 0, end: 0.1, grouped: true))
        }
        state.click(gray(0))
        try expect(state.navigation.current == 0 && !state.navigation.canGoBack, "already here")
        state.click(gray(tree.items[0].children[0]))
        try expect(state.navigation.current == tree.items[0].children[0], "gray slice opens its folder")
        // A second click read before the next frame still means the old frame's target.
        state.click(gray(tree.items[0].children[0]))
        state.back()
        try expect(state.navigation.current == 0, "one click, one step")

        // Narrow windows have no chart but still hover rows.
        let narrow = TerminalScreen(&state, width: 60, height: 20, palette: palette, pointer: (5, 3))
        try expect(narrow.layout.chart == nil && narrow.hover == .row(state.ids[1]), "narrow")
    }

    private static func terminalColors() throws {
        let root = Script(1, [("large", file(2, 6000, 6000)), ("mid", file(3, 3970, 3970)), ("thin", file(4, 30, 30))])
        var state = TerminalState(tree: run(root))
        let palette = TerminalPalette()
        // The second slice, at its own brightness and faded.
        let full = palette.code(TerminalPalette.shade(BranchColors.shades[1], 0.84))
        let faded = palette.code(TerminalPalette.shade(BranchColors.shades[1], 0.84 * 0.65))
        func chart(_ pointer: (column: Int, row: Int)?) -> (String, TerminalScreen) {
            let screen = TerminalScreen(&state, width: 160, height: 60, palette: palette, pointer: pointer)
            return (screen.lines.map { String($0.prefix { $0 != "■" }) }.joined()
                .replacingOccurrences(of: "[48;2", with: "[38;2"), screen)
        }
        let (idle, screen) = chart(nil)
        try expect(idle.contains(full) && !idle.contains(faded), "full color at rest")
        try expect(screen.layout.chart!.rings.sectors == Rings(tree: state.tree, focus: 0, measure: .allocated).sectors
                   && screen.layout.chart!.sector(3) != nil, "a 0.3% slice is drawn, as in the window")
        let (over, _) = chart((screen.layout.listColumn + 3, TerminalLayout.top))
        try expect(over.contains(faded) && !over.contains(full), "pointing at a row fades the others")
        state.move(1)
        try expect(!chart(nil).0.contains(faded), "arrow keys fade nothing")
    }

    private static func terminalStatus() throws {
        try expect(ProgramStatus.idle.sequence == "\u{1B}]7501;state=idle:app=disktide\u{1B}\\", "idle")
        try expect(ProgramStatus.clear.sequence.contains("state=clear"), "clear")
        func message(_ status: ProgramStatus) throws -> String {
            let body = status.sequence.dropFirst("\u{1B}]7501;".count).dropLast(2)
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.,+/=-:")
            try expect(body.unicodeScalars.allSatisfy(allowed.contains) && status.sequence.utf8.count < 4096, "protocol syntax")
            guard let field = body.split(separator: ":").first(where: { $0.hasPrefix("msg=") }),
                  let data = Data(base64Encoded: String(field.dropFirst(4))) else { throw TestError("no message") }
            try expect(data.count <= 2048, "protocol length")
            return String(decoding: data, as: UTF8.self)
        }
        try expect(try message(.working("Scanning /é;:x")) == "Scanning /é;:x", "round trip")
        try expect(try message(.error("bad\u{1B}]0;x\u{7}\nname")) == "bad?]0;x??name", "no control characters")
        _ = try message(.done(String(repeating: "👨‍👩‍👧", count: 900)))
        try expect(TerminalTitle.sequence("/Users/me/a\u{7}b", home: "/Users/me") == "\u{1B}]2;DiskTide ~/a?b\u{1B}\\", "title")
        try expect(TerminalTitle.sequence("/Users/me", home: "/Users/me").contains("DiskTide ~\u{1B}"), "home")
        try expect(TerminalTitle.sequence("/Users/median", home: "/Users/me").contains("/Users/median"), "not under home")
    }

    private static func savedScan() throws {
        let child = Script(2, [("é", file(11, 80, 40000)), ("again", file(11, 80, 40000))])
        let root = Script(1, [("dir", folder(2)), ("locked", folder(9)), ("small", file(12, 8, 100))], ["dir": child])
        let tree = run(root)
        let store = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("scan-\(getpid())")
        defer { try? FileManager.default.removeItem(at: store) }
        try SavedScan.save(tree, date: Date(timeIntervalSince1970: 1000), in: store)
        guard let back = SavedScan.load(tree.root, in: store) else { throw TestError("load failed") }
        try expect(back.date.timeIntervalSince1970 == 1000 && back.tree.stats.usage == tree.stats.usage
                   && back.tree.stats.errorCounts == tree.stats.errorCounts && back.tree.issues == tree.issues, "header")
        try expect(back.tree.items.count == tree.items.count, "count")
        for (a, b) in zip(tree.items, back.tree.items) {
            try expect(a.name == b.name && a.parent == b.parent && a.kind == b.kind && a.usage == b.usage
                       && a.children == b.children && a.logicalOrder == b.logicalOrder && a.problem == b.problem
                       && a.unfinished == b.unfinished && a.issueCount == b.issueCount, "item \(a.name)")
        }
        let path = SavedScan.file(for: tree.root, in: store)
        let mode = try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int
        try expect(mode == 0o600, "private file")
        try expect(SavedScan.load(URL(fileURLWithPath: "/other"), in: store) == nil, "other folder")
        for seconds in [Double.nan, .infinity, -1, 1e300] {
            try SavedScan.save(tree, date: Date(timeIntervalSince1970: seconds), in: store)
            try expect(SavedScan.load(tree.root, in: store) == nil, "impossible date \(seconds)")
        }
        try SavedScan.save(tree, date: Date(timeIntervalSince1970: 1000), in: store)
        let good = try Data(contentsOf: path)
        for bad in [Data(), good.prefix(good.count / 2), Data(good.reversed())] {
            try Data(bad).write(to: path)
            try expect(SavedScan.load(tree.root, in: store) == nil, "damaged file is ignored")
        }
    }

    private static func command() throws {
        let app = "/Applications/DiskTide.app/Contents/MacOS/DiskTide"
        try expect(Command.terminalArguments(["/usr/local/bin/disktide", "/tmp"]) == ["/tmp"], "by path")
        try expect(Command.terminalArguments(["disktide"]) == [], "by name")
        try expect(Command.terminalArguments([app, "--tui", "/tmp"]) == ["/tmp"], "flag")
        try expect(Command.terminalArguments([app]) == nil && Command.terminalArguments([app, "--smoke-test"]) == nil, "window")
        let home = URL(fileURLWithPath: "/Users/me")
        for (path, ok) in [("/Applications/DiskTide.app", true), ("/Users/me/Applications/DiskTide.app", true),
                           ("/Users/me/Downloads/DiskTide.app", false)] {
            try expect(Command.installed(URL(fileURLWithPath: path), home: home) == ok, path)
        }

        let files = FileManager.default
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bin-\(getpid())")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let link = folder.appendingPathComponent("disktide")
        let target = { try files.destinationOfSymbolicLink(atPath: link.path) }
        let executable = URL(fileURLWithPath: app)
        let missing = folder.appendingPathComponent("missing")
        try expect(Command.link(to: executable, in: [missing]) == nil, "no folder")
        try expect(Command.link(to: executable, in: [missing, folder]) == link && target() == app, "first usable folder")
        try expect(Command.link(to: executable, in: [folder]) == link && target() == app, "again")
        try files.removeItem(at: link)
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: "/old/DiskTide Next.app/Contents/MacOS/DiskTide")
        try expect(Command.link(to: executable, in: [folder]) == link && target() == app, "replaces an old link of ours")
        try files.removeItem(at: link)
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/bin/true")
        try expect(Command.link(to: executable, in: [folder]) == nil && target() == "/usr/bin/true", "keeps another link")
        try files.removeItem(at: link)
        try Data("mine".utf8).write(to: link)
        try expect(Command.link(to: executable, in: [folder]) == nil
                   && Data(contentsOf: link) == Data("mine".utf8), "keeps a file")
    }

    private static func deepSummary() throws {
        let deep = Script(4, [("x", file(11, 8, 120)), ("y", file(12, 0, 800))])
        deep.failEnd = true
        let child = Script(2, [("sub", folder(4)), ("extra", file(13, 4, 300))], ["sub": deep])
        let root = Script(1, [("a", folder(2)), ("same", file(11, 8, 120)), ("z", folder(5))],
                          ["a": child, "z": Script(5, [("more", file(14, 9, 21))])])
        let t = Scanner(budget: ScanBudget(detailBytes: 0, shallowBytes: 185)) { _ in root }.scan(base)
        try expect(t.stats.issues == 1 && t.items[0].issueCount == 1 && t.stats.hardLinks == 1, "group propagation")
        try expect(t.stats.usage == Usage(allocated: 10752, logical: 1241), "both totals")
        for item in t.items where item.kind == .folder {
            for metric in Measure.allCases {
                let sum = item.children.reduce(Int64.zero) { $0 + t.items[$1].usage[metric] }
                try expect(sum == item.usage[metric], "retained child sum")
            }
        }
    }
}
