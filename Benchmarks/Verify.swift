import Foundation
import Darwin

// Validation only. The scanner consumes cursors serially, including those
// prepared by workers. Never persist file names or paths from the scan.
private final class Totals {
    var checked = 0, large = 0, vanished = 0, replaced = 0
    var different = 0, differentLarge = 0
    var reference = Usage(), actual = Usage()
    func compare(_ candidate: Metadata, _ reference: Metadata, large: Bool) {
        guard candidate.identity == reference.identity && reference.kind == .file else {
            replaced += 1
            return
        }
        checked += 1
        if large { self.large += 1 }
        _ = actual.add(candidate.usage)
        _ = self.reference.add(reference.usage)
        if candidate.usage != reference.usage {
            different += 1
            if large { differentLarge += 1 }
        }
    }
}

private final class VerifiedCursor: DirectoryCursor {
    private let local: LocalDirectory
    private let totals: Totals
    var identity: FileID { local.identity }
    init(_ local: LocalDirectory, _ totals: Totals) { self.local = local; self.totals = totals }
    func next() throws -> String? { try local.next() }
    func inspect(_ name: String) throws -> Metadata {
        let entry = try local.inspect(name)
        if entry.kind == .file {
            let large = max(entry.usage.allocated, entry.usage.logical) >= 128 * 1024 * 1024
            let sample = (entry.identity.inode &* 11400714819323198485) >> 56 == 0
            if large || sample {
                do {
                    let reference = try local.statEntry(name)
                    totals.compare(entry, reference, large: large)
                } catch { totals.vanished += 1 }
            }
        }
        return entry
    }
    func descend(_ name: String, expected: FileID) throws -> any DirectoryCursor {
        guard let next = try local.descend(name, expected: expected) as? LocalDirectory else {
            throw ReadFailure("Unexpected cursor")
        }
        return VerifiedCursor(next, totals)
    }
}

@main enum Verify {
    static func main() {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let counts = Totals()
        let start = DispatchTime.now().uptimeNanoseconds
        var next = 1_000_000
        let tree = Scanner { try VerifiedCursor(LocalDirectory($0), counts) }.scan(url, progress: { value in
            if value.entries >= next {
                FileHandle.standardError.write(Data("entries=\(value.entries) checked=\(counts.checked)\n".utf8))
                next += 1_000_000
            }
        })
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        print("entries=\(tree.stats.entries) errors=\(tree.stats.issues) end=\(tree.end) elapsed=\(elapsed)")
        print("checked=\(counts.checked) large=\(counts.large) different=\(counts.different) differentLarge=\(counts.differentLarge) unavailable=\(counts.vanished) replaced=\(counts.replaced)")
        print("sampled-name sums before hard-link deduplication")
        print("candidate=\(counts.actual) stat=\(counts.reference)")
    }
}
