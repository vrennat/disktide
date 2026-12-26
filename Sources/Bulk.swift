import Foundation
import Darwin

// getattrlistbulk returns variable-length, 4-byte packed fields. No structure
// casts. A malformed record must never be interpreted as an empty directory.
struct BulkEntry: Sendable {
    let name: String
    let metadata: Metadata?
}

struct BulkPage {
    static let capacity = 32768
    private static let common = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_ERROR)
        | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_DEVID) | UInt32(ATTR_CMN_OBJTYPE)
        | UInt32(ATTR_CMN_FLAGS) | UInt32(ATTR_CMN_FILEID)
    private static let file = UInt32(ATTR_FILE_ALLOCSIZE) | UInt32(ATTR_FILE_DATALENGTH)
    private static let dir = UInt32(ATTR_DIR_MOUNTSTATUS)

    static func read(_ fd: Int32) throws -> [BulkEntry] {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = common
        request.dirattr = dir
        request.fileattr = file
        return try withUnsafeTemporaryAllocation(byteCount: capacity, alignment: 8) { buffer in
            let n = getattrlistbulk(fd, &request, buffer.baseAddress!, buffer.count, 0)
            guard n >= 0 else { throw ReadFailure(errno) }
            if n == 0 { return [] }
            return try decode(UnsafeRawBufferPointer(buffer), count: Int(n))
        }
    }

    static func decode(_ page: UnsafeRawBufferPointer, count: Int) throws -> [BulkEntry] {
        let malformed = ReadFailure("Invalid bulk directory record")
        guard count >= 0, count <= page.count / 24 else { throw malformed }
        var records = [BulkEntry]()
        records.reserveCapacity(count)
        var start = 0
        for _ in 0..<count {
            guard start <= page.count - 24 else { throw malformed }
            let length = Int(page.loadUnaligned(fromByteOffset: start, as: UInt32.self))
            guard length >= 24, length <= page.count - start else { throw malformed }
            let end = start + length
            var offset = start + 4
            func take<T>(_ type: T.Type) throws -> T {
                guard offset <= end - MemoryLayout<T>.size else { throw malformed }
                defer { offset += MemoryLayout<T>.size }
                return page.loadUnaligned(fromByteOffset: offset, as: type)
            }
            let bits = try take(UInt32.self)
            _ = try take(UInt32.self) // volume
            let dirs = try take(UInt32.self)
            let files = try take(UInt32.self)
            _ = try take(UInt32.self) // fork
            guard bits & UInt32(ATTR_CMN_NAME) != 0 else { throw malformed }
            let error = bits & UInt32(ATTR_CMN_ERROR) == 0 ? 0 : try take(UInt32.self)
            let reference = offset
            let nameStart = reference + Int(try take(Int32.self))
            let nameLength = Int(try take(UInt32.self))
            guard nameStart >= offset, nameLength > 1, nameStart <= end - nameLength,
                  page[nameStart + nameLength - 1] == 0 else { throw malformed }
            let bytes = page[nameStart..<(nameStart + nameLength - 1)]
            guard !bytes.contains(0), !bytes.contains(47),
                  let name = String(validatingCString: page.baseAddress!.advanced(by: nameStart).assumingMemoryBound(to: CChar.self)), name != ".", name != ".."
            else { throw malformed }
            start = end
            // Missing fields, errors, and exceptional inode types are retried
            // by name against the same descriptor with AT_SYMLINK_NOFOLLOW.
            var metadata: Metadata?
            let required = common & ~UInt32(ATTR_CMN_ERROR)
            if error == 0 && bits & required == required {
                let device = try take(Int32.self)
                let type = try take(UInt32.self)
                let flags = try take(UInt32.self)
                let id = FileID(device: device, inode: try take(UInt64.self))
                let exceptional = UInt32(UF_COMPRESSED) | UInt32(SF_DATALESS) | UInt32(SF_FIRMLINK)
                if flags & exceptional == 0 {
                    if type == 1 && files & file == file { // VREG
                        let alloc = try take(Int64.self)
                        let size = try take(Int64.self)
                        if alloc >= 0 && size >= 0 && alloc % 512 == 0 {
                            metadata = Metadata(identity: id, kind: .file,
                                                usage: Usage(allocated: alloc, logical: size))
                        }
                    } else if type == 2 && dirs & dir == dir { // VDIR
                        let status = try take(UInt32.self)
                        if status == 0 { metadata = Metadata(identity: id, kind: .folder) }
                    } else if type == 5 { // VLNK, never a target
                        metadata = Metadata(identity: id, kind: .link)
                    }
                }
                guard offset <= nameStart else { throw malformed }
            }
            records.append(BulkEntry(name: name, metadata: metadata))
        }
        return records
    }
}
