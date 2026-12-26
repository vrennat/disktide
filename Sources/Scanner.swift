import Foundation

struct Scanner {
    // An optional explicit stop is useful for tests and small preview runs.
    private let limit: Int
    private let budget: ScanBudget
    private let measure: Measure
    private let openRoot: (URL) throws -> any DirectoryCursor

    init(limit: Int = .max, budget: ScanBudget = ScanBudget(), measure: Measure = .allocated,
         openRoot: @escaping (URL) throws -> any DirectoryCursor = { try LocalDirectory($0) }) {
        self.limit = limit
        self.budget = budget
        self.measure = measure
        self.openRoot = openRoot
    }

    func scan(_ root: URL, cancelled: () -> Bool = { false },
              progress: (ProgressInfo) -> Void = { _ in }) -> DiskTree {
        let run = Walk(root, budget, measure)
        do {
            if cancelled() { run.end = .cancelled }
            else { try run.start(openRoot(root)) }
        } catch { run.recordIssue(0, error.localizedDescription) }
        var reportAt = ContinuousClock.now
        while !run.stack.isEmpty {
            if cancelled() { run.end = .cancelled; break }
            if ContinuousClock.now >= reportAt {
                progress(run.snapshot())
                reportAt = .now + .milliseconds(100)
            }
            if !run.step(limit: limit) { break }
        }
        (run.stack.first?.cursor as? LocalDirectory)?.stopReading()
        while !run.stack.isEmpty { run.finishFolder(interrupted: true) }
        if cancelled(), run.end == .complete { run.end = .cancelled }
        if run.end != .complete { run.items[0].unfinished = true }
        progress(run.snapshot())
        return DiskTree(root: root, items: run.items, stats: run.stats, end: run.end, issues: run.issues,
                        stuckOn: run.stuckOn)
    }
}

private final class Walk {
    struct Frame {
        let id: Int
        let cursor: any DirectoryCursor
        let name: String
        var group: Int?
    }
    var stack = [Frame]()
    var items = ItemStore()
    var stats = ProgressInfo()
    var issues = [Int]()
    var stuckOn: String?
    var end = ScanEnd.complete
    private var device: Int32 = 0
    private var index = IdentityIndex()
    private var budget: ScanBudget
    private let measure: Measure
    private var leaders = [Leader]()
    private var branchStart = Usage()

    init(_ root: URL, _ budget: ScanBudget, _ measure: Measure) {
        self.budget = budget
        self.measure = measure
        let name = root.path == "/" ? "/" : root.lastPathComponent
        items.append(Item(name: name, parent: nil, kind: .folder))
        stats.current = name
    }

    func start(_ cursor: any DirectoryCursor) {
        device = cursor.identity.device
        index.remember(cursor.identity.inode, folder: true, id: 0)
        stack.append(Frame(id: 0, cursor: cursor, name: items[0].name))
    }

    private func rank(_ leader: Leader, in list: inout [Leader]) {
        guard leader.usage[measure] > 0 else { return }
        if list.count == 5 && leader.usage[measure] <= list[4].usage[measure] { return }
        let at = list.firstIndex(where: { $0.usage[measure] < leader.usage[measure] }) ?? list.count
        list.insert(leader, at: at)
        if list.count > 5 { list.removeLast() }
    }

    func snapshot() -> ProgressInfo {
        var view = stats
        view.leaders = leaders
        if stack.count > 1 {
            // A depth-first walk has at most one unfinished top-level branch.
            let done = branchStart
            let usage = Usage(allocated: stats.usage.allocated - done.allocated,
                              logical: stats.usage.logical - done.logical)
            rank(Leader(name: stack[1].name, usage: usage, ongoing: true), in: &view.leaders)
        }
        return view
    }

    func recordIssue(_ id: Int, _ reason: String) {
        let grouped = items[id].kind == .group
        if items[id].problem == nil || grouped {
            stats.issues += 1
            stats.errorCounts[reason, default: 0] += 1
            items[id].issueCount += 1
            if items[id].problem == nil {
                issues.append(id)
                items[id].problem = grouped ? "\(stats.current) · \(reason)" : reason
            }
        }
        items[id].unfinished = true
    }

    // After the detail budget is used, a single group represents **only**
    // the omitted children of this folder. All metadata still passes through
    // the same identity index, error handling and accounting.
    private func destination(_ name: String, _ frame: Frame, _ kind: ItemKind) -> Int {
        if items[frame.id].kind == .group { return frame.id }
        let id = items.count
        if budget.keep(name: name, depth: stack.count, folder: kind == .folder) {
            items.append(Item(name: name, parent: frame.id, kind: kind))
        } else {
            if let group = frame.group { return group }
            items.append(Item(name: "Summarized entries", parent: frame.id, kind: .group))
            stack[stack.count - 1].group = id
        }
        items[frame.id].children.append(id)
        return id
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
            stats.current = frame.name
            recordIssue(frame.id, error.localizedDescription)
            finishFolder(interrupted: true)
            return true
        }
        guard stats.entries < limit else { end = .limit; return false }
        guard index.cost < budget.indexBytes else { end = .memory; return false }
        stats.entries += 1
        stats.current = name
        let info: Metadata
        do { info = try frame.cursor.inspect(name) }
        catch {
            let id = destination(name, frame, .unavailable)
            if items[id].kind == .group { stats.grouped += 1; items[id].grouped += 1 }
            recordIssue(id, error.localizedDescription)
            if items[id].kind != .group { items[frame.id].issueCount += 1 }
            return true
        }
        let key = info.identity
        let kind: ItemKind = key.device == device ? info.kind : .mount
        let id = destination(name, frame, kind)
        let grouped = items[id].kind == .group
        if grouped { stats.grouped += 1; items[id].grouped += 1 }
        switch kind {
        case .folder:
            if let first = index.lookup(key.inode, folder: true) {
                if !grouped { items[id].kind = .revisited(first) }
                stats.revisited += 1
            } else {
                stats.folders += 1
                do {
                    guard !info.placeholder else { throw ReadFailure("Cloud-only folder left offline") }
                    guard stack.count < budget.maxDepth else { throw ReadFailure("Folder depth budget reached") }
                    let child = try frame.cursor.descend(name, expected: key)
                    index.remember(key.inode, folder: true, id: id)
                    if frame.id == 0 { branchStart = stats.usage }
                    stack.append(Frame(id: id, cursor: child, name: name))
                } catch is CancellationError {
                    items[id].unfinished = true
                    stuckOn = OpenLog.shared.oldest
                    end = .cancelled
                    return false
                } catch {
                    recordIssue(id, error.localizedDescription)
                    if items[id].kind != .group { items[frame.id].issueCount += 1 }
                }
            }
        case .file:
            if let first = index.lookup(key.inode, folder: false) {
                if !grouped { items[id].kind = .duplicate(first) }
                stats.hardLinks += 1
            } else {
                index.remember(key.inode, folder: false, id: id)
                stats.files += 1
                if !stats.usage.add(info.usage) { recordIssue(0, "Total exceeds 64-bit range") }
                if !items[id].usage.add(info.usage) { recordIssue(id, "Size overflow") }
                if !grouped && !items[frame.id].usage.add(info.usage) { recordIssue(frame.id, "Size overflow") }
                if frame.id == 0 { rank(Leader(name: name, usage: info.usage, ongoing: false), in: &leaders) }
            }
        case .mount: stats.mounts += 1
        case .link: stats.symlinks += 1
        case .special: stats.special += 1
        default: recordIssue(id, "Unreadable metadata")
        }
        return true
    }

    func finishFolder(interrupted: Bool) {
        let frame = stack.removeLast()
        let id = frame.id
        if interrupted { items[id].unfinished = true }
        if let parent = stack.last?.id {
            // Nested frames inside the same summary accumulate directly into
            // it. Only transfer a folder's bytes when leaving its owner.
            if id == parent { return }
            let child = items[id]
            if child.kind == .group {
                if parent == 0 {
                    let usage = Usage(allocated: stats.usage.allocated - branchStart.allocated,
                                      logical: stats.usage.logical - branchStart.logical)
                    rank(Leader(name: frame.name, usage: usage, ongoing: interrupted), in: &leaders)
                }
                // This group can have several suppressed sibling folders. Its
                // combined bytes are transferred once when the parent closes.
                return
            }
        }
        if let group = frame.group {
            let summary = items[group]
            // All omitted siblings share one row and one contribution.
            if !items[id].usage.add(summary.usage) { recordIssue(id, "Size overflow") }
            items[id].issueCount += summary.issueCount
        }
        if let parent = stack.last?.id {
            let child = items[id]
            if !items[parent].usage.add(child.usage) { recordIssue(parent, "Size overflow") }
            items[parent].issueCount += child.issueCount
            if parent == 0 { rank(Leader(name: child.name, usage: child.usage, ongoing: interrupted), in: &leaders) }
        }
        guard items[id].children.count > 1 else { return }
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
