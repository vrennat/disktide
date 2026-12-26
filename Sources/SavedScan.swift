import Foundation

// The last complete --tui scan of each folder. A compact binary file in
// compressed chunks, readable only by the user. Anything unexpected on load
// means "no saved scan", never a crash.
struct SavedScan: Sendable {
    let tree: DiskTree
    let date: Date

    private static let magic: UInt32 = 0x44540001   // "DT", format 1
    private static let chunk = 4 << 20

    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.tanner.DiskTide.Next/scans", isDirectory: true)
    }

    static func file(for root: URL, in directory: URL = directory) -> URL {
        // FNV-1a: stable between launches, unlike Hashable.
        let hash = root.path.utf8.reduce(0xcbf29ce484222325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return directory.appendingPathComponent(String(hash, radix: 16) + ".scan")
    }

    static func save(_ tree: DiskTree, date: Date = Date(), in directory: URL = directory) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let target = file(for: tree.root, in: directory)
        let temporary = target.appendingPathExtension("\(getpid()).tmp")
        guard files.createFile(atPath: temporary.path, contents: nil,
                               attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? files.removeItem(at: temporary) }
        var out = Writer(handle: try FileHandle(forWritingTo: temporary))
        out.put(magic)
        out.put(tree.root.path)
        out.put(date.timeIntervalSince1970.bitPattern)
        let s = tree.stats
        for count in [s.grouped, s.entries, s.files, s.folders, s.hardLinks, s.revisited,
                      s.symlinks, s.mounts, s.special, s.issues] { out.put(count) }
        out.put(s.usage.allocated)
        out.put(s.usage.logical)
        out.put(s.errorCounts.count)
        for (reason, count) in s.errorCounts { out.put(reason); out.put(count) }
        out.put(tree.issues)
        out.put(tree.items.count)
        for item in tree.items {
            out.put(item.name)
            out.put(item.parent ?? -1)
            let (kind, other): (UInt8, Int?) = switch item.kind {
            case .folder: (0, nil)
            case .file: (1, nil)
            case .link: (2, nil)
            case .mount: (3, nil)
            case .special: (4, nil)
            case .unavailable: (5, nil)
            case .group: (6, nil)
            case .duplicate(let id): (7, id)
            case .revisited(let id): (8, id)
            }
            out.put(kind)
            if let other { out.put(other) }
            out.put(item.usage.allocated)
            out.put(item.usage.logical)
            out.put(item.children)
            out.put(UInt8((item.logicalOrder == nil ? 0 : 1) | (item.problem == nil ? 0 : 2) | (item.unfinished ? 4 : 0)))
            if let order = item.logicalOrder { out.put(order) }
            if let problem = item.problem { out.put(problem) }
            out.put(item.issueCount)
            out.put(item.grouped)
            try out.flush(over: chunk)
        }
        try out.flush(over: 0)
        try out.handle.close()
        guard rename(temporary.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    static func load(_ root: URL, in directory: URL = directory) -> SavedScan? {
        guard let handle = try? FileHandle(forReadingFrom: file(for: root, in: directory)) else { return nil }
        defer { try? handle.close() }
        var input = Reader(handle: handle)
        return try? decode(&input, root)
    }

    private static func decode(_ input: inout Reader, _ root: URL) throws -> SavedScan {
        guard try input.number(UInt32.self) == magic, try input.string() == root.path else { throw Damaged() }
        let seconds = Double(bitPattern: try input.number(UInt64.self))
        guard (0..<1e11).contains(seconds) else { throw Damaged() }
        var s = ProgressInfo()
        s.grouped = try input.int(); s.entries = try input.int(); s.files = try input.int()
        s.folders = try input.int(); s.hardLinks = try input.int(); s.revisited = try input.int()
        s.symlinks = try input.int(); s.mounts = try input.int(); s.special = try input.int()
        s.issues = try input.int()
        s.usage.allocated = try input.number(Int64.self)
        s.usage.logical = try input.number(Int64.self)
        for _ in 0..<(try input.count()) {
            let reason = try input.string()
            s.errorCounts[reason] = try input.int()
        }
        let issues = try input.ids()
        let total = try input.count()
        var items = ItemStore()
        for id in 0..<total {
            let name = try input.string()
            let parent = try input.int()
            // Parents precede children, so no walk up or down can loop.
            guard id == 0 ? parent == -1 : (0..<id).contains(parent) else { throw Damaged() }
            func other() throws -> Int {
                let value = try input.int()
                guard (0..<total).contains(value) else { throw Damaged() }
                return value
            }
            let kind: ItemKind = switch try input.number(UInt8.self) {
            case 0: .folder
            case 1: .file
            case 2: .link
            case 3: .mount
            case 4: .special
            case 5: .unavailable
            case 6: .group
            case 7: .duplicate(try other())
            case 8: .revisited(try other())
            default: throw Damaged()
            }
            var item = Item(name: name, parent: parent < 0 ? nil : parent, kind: kind)
            item.usage.allocated = try input.number(Int64.self)
            item.usage.logical = try input.number(Int64.self)
            func below() throws -> [Int] {
                let ids = try input.ids()
                guard ids.allSatisfy({ $0 > id && $0 < total }) else { throw Damaged() }
                return ids
            }
            item.children = try below()
            let flags = try input.number(UInt8.self)
            if flags & 1 != 0 { item.logicalOrder = try below() }
            if flags & 2 != 0 { item.problem = try input.string() }
            item.unfinished = flags & 4 != 0
            item.issueCount = try input.int()
            item.grouped = try input.int()
            items.append(item)
        }
        guard total > 0, issues.allSatisfy({ (0..<total).contains($0) }) else { throw Damaged() }
        return SavedScan(tree: DiskTree(root: root, items: items, stats: s, end: .complete, issues: issues),
                         date: Date(timeIntervalSince1970: seconds))
    }

    private struct Damaged: Error {}

    private struct Writer {
        let handle: FileHandle
        var bytes = [UInt8]()

        mutating func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        mutating func put(_ value: Int) { put(Int64(value)) }
        mutating func put(_ text: String) {
            put(UInt32(text.utf8.count))
            bytes.append(contentsOf: text.utf8)
        }
        mutating func put(_ ids: [Int]) {
            put(UInt32(ids.count))
            for id in ids { put(UInt32(id)) }
        }
        mutating func flush(over size: Int) throws {
            guard bytes.count > size else { return }
            let packed = try (Data(bytes) as NSData).compressed(using: .lz4) as Data
            var length = UInt32(packed.count).littleEndian
            try handle.write(contentsOf: Data(bytes: &length, count: 4))
            try handle.write(contentsOf: packed)
            bytes.removeAll(keepingCapacity: true)
        }
    }

    private struct Reader {
        let handle: FileHandle
        var bytes = [UInt8]()
        var at = 0

        private mutating func need(_ n: Int) throws {
            while bytes.count - at < n {
                guard let head = try handle.read(upToCount: 4), head.count == 4 else { throw Damaged() }
                let length = head.reversed().reduce(0) { $0 << 8 | Int($1) }
                guard length > 0, length <= 4 * SavedScan.chunk,
                      let packed = try handle.read(upToCount: length), packed.count == length else { throw Damaged() }
                let plain = try (packed as NSData).decompressed(using: .lz4) as Data
                bytes.removeFirst(at)
                at = 0
                bytes.append(contentsOf: plain)
            }
        }
        mutating func number<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let size = MemoryLayout<T>.size
            try need(size)
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) }
            at += size
            return T(littleEndian: value)
        }
        mutating func int() throws -> Int { Int(try number(Int64.self)) }
        mutating func count() throws -> Int {
            let value = try int()
            guard value >= 0, value < 1 << 31 else { throw Damaged() }
            return value
        }
        mutating func string() throws -> String {
            let length = Int(try number(UInt32.self))
            guard length <= 1 << 20 else { throw Damaged() }
            try need(length)
            defer { at += length }
            return String(decoding: bytes[at..<at + length], as: UTF8.self)
        }
        mutating func ids() throws -> [Int] {
            let n = Int(try number(UInt32.self))
            guard n <= 1 << 26 else { throw Damaged() }
            try need(n * 4)
            var result = [Int]()
            result.reserveCapacity(n)
            for _ in 0..<n { result.append(Int(try number(UInt32.self))) }
            return result
        }
    }
}
