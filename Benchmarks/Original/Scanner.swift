import Foundation

struct Scanner {
    static let entryLimit = 1_500_000
    private let limit: Int
    private let openRoot: (URL) throws -> any DirectoryCursor

    init(limit: Int = Self.entryLimit,
         openRoot: @escaping (URL) throws -> any DirectoryCursor = { try LocalDirectory($0) }) {
        self.limit = limit
        self.openRoot = openRoot
    }

    func scan(_ root: URL, cancelled: () -> Bool = { false },
              progress: (ProgressInfo) -> Void = { _ in }) -> DiskTree {
        let run = Walk(root)
        do {
            if cancelled() { run.end = .cancelled }
            else { try run.start(openRoot(root)) }
        } catch { run.recordIssue(0, error.localizedDescription) }
        var reportAt = ContinuousClock.now
        while !run.stack.isEmpty {
            if cancelled() { run.end = .cancelled; break }
            if ContinuousClock.now >= reportAt {
                progress(run.stats)
                reportAt = .now + .milliseconds(100)
            }
            if !run.step(limit: limit) { break }
        }
        while !run.stack.isEmpty { run.finishFolder(interrupted: true) }
        if cancelled(), run.end == .complete { run.end = .cancelled }
        if run.end != .complete { run.items[0].unfinished = true }
        progress(run.stats)
        return DiskTree(root: root, items: run.items, stats: run.stats, end: run.end, issues: run.issues)
    }
}

// The stack owns only the currently open lineage. A flat index avoids
// recursive descent, deep copies of subtrees and per-entry absolute paths.
private final class Walk {
    struct Frame {
        let id: Int
        let cursor: any DirectoryCursor
    }
    var stack = [Frame]()
    var items: [Item]
    var stats = ProgressInfo()
    var issues = [Int]()
    var end = ScanEnd.complete
    private var device: Int32 = 0
    private var directories = [FileID: Int]()
    // Device has already been checked. Track every inode because a second
    // link can appear after a file was visited with a link count of one.
    private var firstFile = [UInt64: Int]()

    init(_ root: URL) {
        let name = root.path == "/" ? "/" : root.lastPathComponent
        items = [Item(name: name, parent: nil, kind: .folder)]
        stats.current = name
    }
    func start(_ cursor: any DirectoryCursor) {
        device = cursor.identity.device
        directories[cursor.identity] = 0
        stack.append(Frame(id: 0, cursor: cursor))
    }

    func recordIssue(_ id: Int, _ reason: String) {
        if items[id].problem == nil {
            stats.issues += 1
            issues.append(id)
            items[id].issueCount += 1
            items[id].problem = reason
        }
        items[id].unfinished = true
    }

    func step(limit: Int) -> Bool {
        guard let frame = stack.last else { return false }
        let name: String
        do {
            guard let value = try frame.cursor.next() else {
                finishFolder(interrupted: false)
                return true
            }
            name = value
        } catch {
            recordIssue(frame.id, error.localizedDescription)
            finishFolder(interrupted: true)
            return true
        }
        guard stats.entries < limit else { end = .limit; return false }
        stats.entries += 1
        stats.current = name
        let id = items.count
        items.append(Item(name: name, parent: frame.id, kind: .unavailable))
        items[frame.id].children.append(id)
        do {
            let info = try frame.cursor.inspect(name)
            let key = info.identity
            guard key.device == device else {
                stats.mounts += 1
                items[id].kind = .mount
                return true
            }
            items[id].kind = info.kind
            switch info.kind {
            case .folder:
                if let first = directories[key] {
                    items[id].kind = .revisited(first)
                    stats.revisited += 1
                } else {
                    stats.folders += 1
                    let child = try frame.cursor.descend(name, expected: key)
                    directories[key] = id
                    stack.append(Frame(id: id, cursor: child))
                }
            case .file:
                if let first = firstFile[key.inode] {
                    items[id].kind = .duplicate(first)
                    stats.hardLinks += 1
                } else {
                    firstFile[key.inode] = id
                    items[id].usage = info.usage
                    stats.files += 1
                    if !stats.usage.add(info.usage) { recordIssue(0, "Total exceeds 64-bit range") }
                    if !items[frame.id].usage.add(info.usage) { recordIssue(frame.id, "Size overflow") }
                }
            case .link: stats.symlinks += 1
            case .special: stats.special += 1
            default: recordIssue(id, "Unreadable metadata")
            }
        } catch { recordIssue(id, error.localizedDescription) }
        // Failed opens and failed stats never push a frame to unwind.
        if items[id].problem != nil { items[frame.id].issueCount += 1 }
        return true
    }

    func finishFolder(interrupted: Bool) {
        let id = stack.removeLast().id
        if interrupted { items[id].unfinished = true }
        if let parent = items[id].parent {
            let child = items[id]
            if !items[parent].usage.add(child.usage) { recordIssue(parent, "Size overflow") }
            items[parent].issueCount += child.issueCount
        }
        guard items[id].children.count > 1 else { return }
        // Sort off the UI thread, storing a second ordering only if it differs.
        let order = items[id].children.sorted { before($0, $1, .allocated) }
        items[id].children = order
        if !order.indices.dropFirst().allSatisfy({ !before(order[$0], order[$0 - 1], .logical) }) {
            items[id].logicalOrder = order.sorted { before($0, $1, .logical) }
        }
    }

    private func before(_ a: Int, _ b: Int, _ measure: Measure) -> Bool {
        let left = items[a].usage[measure], right = items[b].usage[measure]
        return left == right ? items[a].name < items[b].name : left > right
    }
}
