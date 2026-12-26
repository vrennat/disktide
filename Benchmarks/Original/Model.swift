import Foundation

enum Measure: String, CaseIterable, Sendable {
    case allocated = "Allocated"
    case logical = "Logical"
}

struct Usage: Equatable, Sendable {
    var allocated: Int64 = 0
    var logical: Int64 = 0
    subscript(_ measure: Measure) -> Int64 { measure == .allocated ? allocated : logical }

    // Some virtual filesystems advertise extreme lengths. Never wrap around.
    mutating func add(_ other: Usage) -> Bool {
        let a = allocated.addingReportingOverflow(other.allocated)
        let l = logical.addingReportingOverflow(other.logical)
        allocated = a.overflow ? .max : a.partialValue
        logical = l.overflow ? .max : l.partialValue
        return !(a.overflow || l.overflow)
    }
}

enum ItemKind: Equatable, Sendable {
    case folder, file, link, mount, special, unavailable
    case duplicate(Int), revisited(Int)

    var label: String {
        switch self {
        case .folder: "Folder"
        case .file: "File"
        case .link: "Symbolic link skipped"
        case .mount: "Other volume skipped"
        case .special: "Special file skipped"
        case .unavailable: "Unavailable"
        case .duplicate: "Hard link counted elsewhere"
        case .revisited: "Folder already visited"
        }
    }
    var excluded: Bool { self != .folder && self != .file }
}

struct Item: Sendable {
    let name: String
    let parent: Int?
    var kind: ItemKind
    var usage = Usage()
    var children = [Int]()
    var logicalOrder: [Int]?
    var problem: String?
    var issueCount = 0
    var unfinished = false

    func order(_ measure: Measure) -> [Int] {
        measure == .logical ? logicalOrder ?? children : children
    }
}

struct ProgressInfo: Sendable {
    var entries = 0
    var files = 0
    var folders = 0
    var hardLinks = 0
    var revisited = 0
    var symlinks = 0
    var mounts = 0
    var special = 0
    var issues = 0
    var current = ""
    var usage = Usage()
    var excluded: Int { hardLinks + revisited + symlinks + mounts + special }
}

enum ScanEnd: Equatable, Sendable {
    case complete, cancelled, limit
}

struct DiskTree: Sendable {
    let root: URL
    let items: [Item]
    let stats: ProgressInfo
    let end: ScanEnd
    let issues: [Int]

    var partial: Bool { end != .complete || stats.issues > 0 }
    func trail(_ id: Int) -> [Int] {
        var path = [Int]()
        var next: Int? = id
        while let index = next {
            path.append(index)
            next = items[index].parent
        }
        return path.reversed()
    }
    func url(_ id: Int) -> URL {
        trail(id).dropFirst().reduce(root) { url, i in
            url.appendingPathComponent(items[i].name, isDirectory: items[i].kind == .folder)
        }
    }
    func detail(_ id: Int) -> String {
        let item = items[id]
        if let error = item.problem { return error }
        switch item.kind {
        case .duplicate(let original), .revisited(let original):
            return "Counted at \(url(original).path)"
        case .folder:
            if item.unfinished { return "Incomplete folder" }
            if item.issueCount > 0 { return "\(item.issueCount.formatted()) scan issues" }
            return "\(item.children.count.formatted()) " + (item.children.count == 1 ? "item" : "items")
        default: return item.kind.label
        }
    }
}

struct Navigation {
    private(set) var history = [0]
    private(set) var selection: Int?
    var current: Int { history.last! }
    var canGoBack: Bool { history.count > 1 }

    // Drilling through an outer ring is a single visit. Back restores the prior view.
    mutating func visit(_ id: Int, in tree: DiskTree) {
        guard tree.items.indices.contains(id) else { return }
        if tree.items[id].kind == .folder {
            if current != id { history.append(id) }
            selection = nil
        } else {
            if let parent = tree.items[id].parent, parent != current { history.append(parent) }
            selection = id
        }
    }
    mutating func back() {
        if canGoBack { history.removeLast() }
        selection = nil
    }
}

enum ByteText {
    static func short(_ count: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        var value = Double(count)
        var index = 0
        while value >= 999.5 && index < units.count - 1 {
            value /= 1000
            index += 1
        }
        let digits = index == 0 || value >= 100 ? 0 : value >= 10 ? 1 : 2
        return value.formatted(.number.precision(.fractionLength(0...digits))) + " " + units[index]
    }

    static func share(_ count: Int64, of total: Int64) -> String {
        guard total > 0 else { return "—" }
        if count == 0 { return "0%" }
        let pct = Double(count) / Double(total) * 100
        if pct < 0.1 { return "<0.1%" }
        return pct.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }
}
