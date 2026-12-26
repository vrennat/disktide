import Foundation
import Darwin

struct FileID: Hashable {
    let device: Int32
    let inode: UInt64
}

struct Metadata {
    let identity: FileID
    let kind: ItemKind
    var usage = Usage()
}

// The cursor is owned by one scan thread. Tests can provide deterministic
// permissions, device boundaries, and mid-stream filesystem failures.
protocol DirectoryCursor: AnyObject {
    var identity: FileID { get }
    func next() throws -> String?
    func inspect(_ name: String) throws -> Metadata
    func descend(_ name: String, expected: FileID) throws -> any DirectoryCursor
}

private struct ReadFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ code: Int32) { message = String(cString: strerror(code)) }
    init(_ message: String) { self.message = message }
}

final class LocalDirectory: DirectoryCursor {
    let identity: FileID
    private let stream: UnsafeMutablePointer<DIR>
    private let descriptor: Int32
    private static let flags = O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK

    convenience init(_ root: URL) throws {
        guard root.isFileURL else { throw ReadFailure("Choose a local filesystem location.") }
        let fd = root.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, Self.flags)
        }
        try self.init(fd: fd, expected: nil)
    }

    private init(fd: Int32, expected: FileID?) throws {
        guard fd >= 0 else { throw ReadFailure(errno) }
        var info = stat()
        guard fstat(fd, &info) == 0 else {
            let error = ReadFailure(errno)
            close(fd)
            throw error
        }
        let found = FileID(device: info.st_dev, inode: info.st_ino)
        guard expected == nil || found == expected else {
            close(fd)
            throw ReadFailure("Folder changed while scanning")
        }
        guard let handle = fdopendir(fd) else {
            let error = ReadFailure(errno)
            close(fd)
            throw error
        }
        stream = handle // closedir owns fd from here on
        descriptor = fd
        identity = found
    }

    deinit { closedir(stream) }

    func next() throws -> String? {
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
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw ReadFailure(errno)
        }
        let id = FileID(device: info.st_dev, inode: info.st_ino)
        let type = info.st_mode & S_IFMT
        if type == S_IFDIR { return Metadata(identity: id, kind: .folder) }
        if type == S_IFLNK { return Metadata(identity: id, kind: .link) }
        guard type == S_IFREG else { return Metadata(identity: id, kind: .special) }
        let blocks = Int64(info.st_blocks).multipliedReportingOverflow(by: 512)
        guard !blocks.overflow, blocks.partialValue >= 0, info.st_size >= 0 else {
            throw ReadFailure("Invalid file size")
        }
        return Metadata(identity: id, kind: .file,
                        usage: Usage(allocated: blocks.partialValue, logical: Int64(info.st_size)))
    }

    func descend(_ name: String, expected: FileID) throws -> any DirectoryCursor {
        try LocalDirectory(fd: openat(descriptor, name, Self.flags), expected: expected)
    }
}
