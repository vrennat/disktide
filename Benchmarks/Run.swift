import Foundation
import Darwin

// Generated on demand, without creating a million temporary files.
private final class Generated: DirectoryCursor {
    let identity: FileID
    let count: Int, width: Int
    var i = 0
    init(_ n: UInt64 = 1, count: Int, width: Int) {
        identity = FileID(device: 7, inode: n)
        self.count = count
        self.width = width
    }
    func next() throws -> String? {
        guard i < count else { return nil }
        i += 1
        return identity.inode == 1 ? "folder-\(i)" : "photo-\(i)-sample.raw"
    }
    func inspect(_ name: String) throws -> Metadata {
        if identity.inode == 1 { return Metadata(identity: FileID(device: 7, inode: UInt64(i + 1)), kind: .folder) }
        let value = UInt64((Int(identity.inode) - 2) * width + i)
        let key = FileID(device: 7, inode: value % 16 == 0 ? value - 1 : value)
        if value % 64 == 1 { return Metadata(identity: key, kind: .link) }
        return Metadata(identity: key, kind: .file,
                        usage: Usage(allocated: Int64(key.inode % 17) * 4096, logical: Int64(key.inode % 31) * 3011))
    }
    func descend(_ name: String, expected: FileID) throws -> any DirectoryCursor {
        Generated(expected.inode, count: width, width: width)
    }
}

@main enum Bench {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 2 || args.count == 4 else { print("Pass a directory or --synthetic DIRS WIDTH"); exit(2) }
        let synthetic = args[1] == "--synthetic"
        let url = URL(fileURLWithPath: synthetic ? "/generated" : args[1], isDirectory: true)
        let scanner = synthetic ? Scanner(openRoot: { _ in Generated(count: Int(args[2])!, width: Int(args[3])!) }) : Scanner()
        let start = DispatchTime.now().uptimeNanoseconds
        func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }
        var tick: Double?, ranked: Double?
        #if !BASELINE
        var nextReport = 10.0
        #endif
        let result = scanner.scan(url, cancelled: { Task.isCancelled }) { value in
            if tick == nil && value.entries > 0 { tick = elapsed() }
            #if !BASELINE
            if elapsed() >= nextReport {
                let summary = "t=\(Int(elapsed())) entries=\(value.entries) issues=\(value.issues) grouped=\(value.grouped)\n"
                FileHandle.standardError.write(Data(summary.utf8))
                nextReport += 10
            }
            if ranked == nil && !value.leaders.isEmpty { ranked = elapsed() }
            #endif
        }
        let seconds = elapsed()
        var r = rusage()
        getrusage(RUSAGE_SELF, &r)
        let s = result.stats
        let cpu = Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6
        let totals = result.items[0].usage
        precondition(totals == s.usage)
        print("scope=\(url.lastPathComponent) wall=\(seconds) cpu=\(cpu) rssMiB=\(Double(r.ru_maxrss)/1048576) tick=\(tick ?? seconds) ranked=\(ranked ?? seconds) entries=\(s.entries) folders=\(s.folders) files=\(s.files) links=\(s.hardLinks) symlinks=\(s.symlinks) skipped=\(s.excluded) mounts=\(s.mounts) revisited=\(s.revisited) issues=\(s.issues) allocated=\(totals.allocated) logical=\(totals.logical) end=\(result.end) retained=\(result.items.count)")
        #if !BASELINE
        print("grouped=\(s.grouped)")
        for (reason, count) in s.errorCounts.sorted(by: { $0.key < $1.key }) {
            print("issue=\(reason) count=\(count)")
        }
        #else
        if !result.issues.isEmpty {
            let groups = Dictionary(grouping: result.issues) { result.items[$0].problem ?? "other" }
            for (reason, ids) in groups { print("issue=\(reason) retained_count=\(ids.count)") }
        }
        #endif
    }
}
