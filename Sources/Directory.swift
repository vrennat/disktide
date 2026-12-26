import Foundation
import Darwin

struct FileID: Hashable, Sendable {
    let device: Int32
    let inode: UInt64
}

struct Metadata: Sendable {
    let identity: FileID
    let kind: ItemKind
    var usage = Usage()
    var placeholder = false
}

// The cursor is owned by one scan thread. Tests can provide deterministic
// permissions, device boundaries, and mid-stream filesystem failures.
protocol DirectoryCursor: AnyObject {
    var identity: FileID { get }
    func next() throws -> String?
    func inspect(_ name: String) throws -> Metadata
    func descend(_ name: String, expected: FileID) throws -> any DirectoryCursor
}

// Folder opens still waiting on the kernel, so a stalled scan can name the
// one that is stuck and not one queued behind it.
final class OpenLog: @unchecked Sendable {
    static let shared = OpenLog()
    private let lock = NSLock()
    private var waiting = [Int: (parent: Int32, name: String)]()
    private var next = 0

    func begin(_ parent: Int32, _ name: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        next += 1
        waiting[next] = (parent, name)
        return next
    }
    func end(_ token: Int) {
        lock.lock()
        defer { lock.unlock() }
        waiting[token] = nil
    }
    // Call while the parents are still open.
    var oldest: String? {
        lock.lock()
        defer { lock.unlock() }
        guard let first = waiting.min(by: { $0.key < $1.key })?.value else { return nil }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(first.parent, F_GETPATH, &path) == 0 else { return first.name }
        let parent = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return parent + "/" + first.name
    }
}

struct ReadFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ code: Int32) { message = String(cString: strerror(code)) }
    init(_ message: String) { self.message = message }
}

final class LocalDirectory: DirectoryCursor {
    let identity: FileID
    private var stream: UnsafeMutablePointer<DIR>?
    private var page = [BulkEntry]()
    private var position = 0
    private var exhausted = false
    private let bulk: Bool
    private let handle: DirectoryHandle?
    private let descriptor: Int32
    private let pool: PrefetchPool?
    private var pending = [Int: DirectoryTicket]()
    private var lookahead = 0
    private static let flags = O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK

    convenience init(_ root: URL, bulk: Bool = true, workers: Int = 6) throws {
        guard root.isFileURL else { throw ReadFailure("Choose a local filesystem location.") }
        let fd = root.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, Self.flags)
        }
        var fs = statfs()
        let apfs = fd >= 0 && fstatfs(fd, &fs) == 0 && withUnsafeBytes(of: &fs.f_fstypename) {
            $0.starts(with: [97, 112, 102, 115, 0])
        }
        try self.init(fd: fd, expected: nil, bulk: bulk && apfs, pool: workers > 0 && bulk && apfs ? PrefetchPool(width: workers) : nil)
    }

    private init(fd: Int32, expected: FileID?, bulk: Bool, pool: PrefetchPool?) throws {
        guard fd >= 0 else { throw ReadFailure(errno) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let error = ReadFailure(errno)
            close(fd)
            throw error
        }
        if info.st_flags & UInt32(SF_DATALESS) != 0 {
            close(fd)
            throw ReadFailure("Cloud-only folder left offline")
        }
        let found = FileID(device: info.st_dev, inode: info.st_ino)
        guard expected == nil || found == expected else {
            close(fd)
            throw ReadFailure("Folder changed while scanning")
        }
        self.pool = pool
        identity = found
        self.bulk = bulk
        // Without search permission a listing must not bypass per-name errors.
        var listing = fd
        if bulk && faccessat(fd, ".", X_OK, AT_EACCESS) == 0 {
            do {
                var first = try BulkPage.read(fd)
                var finished = first.isEmpty
                // Small directories usually have just one page. Perform the
                // EOF read on the same worker rather than serializing on it.
                if !finished && first.count < 160 && pool != nil {
                    let tail = try BulkPage.read(fd)
                    finished = tail.isEmpty
                    first.append(contentsOf: tail)
                }
                descriptor = fd
                handle = DirectoryHandle(fd)
                page = first
                exhausted = finished
                return
            } catch {
                // Never reuse a descriptor for readdir after a bulk call.
                listing = openat(fd, ".", Self.flags)
                let code = errno
                close(fd)
                guard listing >= 0 else { throw ReadFailure(code) }
            }
        }
        descriptor = listing
        handle = nil
        guard let stream = fdopendir(listing) else {
            let error = ReadFailure(errno)
            close(listing)
            throw error
        }
        self.stream = stream
    }

    deinit {
        if let stream { closedir(stream) }
    }

    func next() throws -> String? {
        guard let stream else {
            if position == page.count {
                if exhausted { return nil }
                page = try BulkPage.read(descriptor)
                position = 0
                lookahead = 0
                if page.isEmpty { exhausted = true; return nil }
            }
            if lookahead <= position || (pending.count < 3 && lookahead < page.count) {
                prepareSiblings()
            }
            position += 1
            return page[position - 1].name
        }
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw ReadFailure(errno) }
                return nil
            }
            let capacity = Int(entry.pointee.d_namlen) + 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: capacity) {
                    String(validatingCString: $0)
                }
            }
            guard let name else { throw ReadFailure("Invalid filename encoding. Folder scan stopped.") }
            if name != "." && name != ".." { return name }
        }
    }

    func inspect(_ name: String) throws -> Metadata {
        if stream == nil && position > 0 {
            let entry = page[position - 1]
            if entry.name == name, let metadata = entry.metadata { return metadata }
        }
        return try statEntry(name)
    }

    func statEntry(_ name: String) throws -> Metadata {
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw ReadFailure(errno)
        }
        let id = FileID(device: info.st_dev, inode: info.st_ino)
        let type = info.st_mode & S_IFMT
        if type == S_IFDIR {
            return Metadata(identity: id, kind: .folder, placeholder: info.st_flags & UInt32(SF_DATALESS) != 0)
        }
        if type == S_IFLNK { return Metadata(identity: id, kind: .link) }
        guard type == S_IFREG else { return Metadata(identity: id, kind: .special) }
        let blocks = Int64(info.st_blocks).multipliedReportingOverflow(by: 512)
        guard !blocks.overflow, blocks.partialValue >= 0, info.st_size >= 0 else {
            throw ReadFailure("Invalid file size")
        }
        return Metadata(identity: id, kind: .file,
                        usage: Usage(allocated: blocks.partialValue, logical: Int64(info.st_size)))
    }

    func stopReading() { pool?.stop() }

    private func prepareSiblings(ahead: Bool = true) {
        guard let pool, let handle else { lookahead = page.count; return }
        lookahead = max(lookahead, position)
        while lookahead < page.count && pending.count < (ahead ? 5 : 2) {
            let entry = page[lookahead]
            guard let info = entry.metadata, info.kind == .folder, info.identity.device == identity.device
            else { lookahead += 1; continue }
            guard let ticket = pool.submit({ [handle] in
                let fd = withExtendedLifetime(handle) {
                    let token = OpenLog.shared.begin(handle.fd, entry.name)
                    defer { OpenLog.shared.end(token) }
                    return openat(handle.fd, entry.name, Self.flags)
                }
                let child = try LocalDirectory(fd: fd, expected: info.identity, bulk: true, pool: pool)
                if ahead { child.prepareSiblings(ahead: false) }
                return child
            }) else {
                break
            }
            pending[lookahead] = ticket
            lookahead += 1
        }
    }

    func descend(_ name: String, expected: FileID) throws -> any DirectoryCursor {
        if position > 0, let ticket = pending.removeValue(forKey: position - 1),
           page[position - 1].name == name, page[position - 1].metadata?.identity == expected {
            let child = try ticket.take()
            // The name can be replaced while an earlier sibling is being read.
            var current = stat()
            guard fstatat(descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw ReadFailure(errno)
            }
            guard current.st_mode & S_IFMT == S_IFDIR, current.st_dev == expected.device,
                  current.st_ino == expected.inode else { throw ReadFailure("Folder changed while scanning") }
            return child
        }
        return try LocalDirectory(fd: openat(descriptor, name, Self.flags), expected: expected, bulk: bulk, pool: pool)
    }
}
