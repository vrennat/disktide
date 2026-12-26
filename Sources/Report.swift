import SwiftUI

struct SizeGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reading sizes").font(.title3.bold())
            Text("**Allocated** sums the blocks macOS reports for each regular file (st_blocks × 512 bytes). **Logical** sums file lengths (st_size). Sparse or compressed files can use less space than their length.")
            Text("Sizes use decimal units (1 GB = 1,000,000,000 bytes). Shares use the current folder total. A dash means excluded, unknown or no total.")
            Text("The first hard link seen gets the bytes. Other links, symbolic links, special files, folder metadata and other mounted filesystems are excluded.")
            Text("**This is not reclaimable space.** APFS clones can share blocks. Snapshots can retain them. Filesystem overhead, purgeable storage and volumes sharing a container can make these totals differ from Finder or Disk Utility.")
        }
        .font(.body).lineSpacing(2).frame(width: 365, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .padding(21)
    }
}

struct ScanReport: View {
    let tree: DiskTree
    @ObservedObject var model: Explorer

    private func field(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }

    var body: some View {
        let stats = tree.stats
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tree.outcome).font(.title2.bold())
                Spacer()
                Button("Done") { model.reportOpen = false }.keyboardShortcut(.defaultAction)
            }
            Text(tree.root.path).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            if tree.partial {
                Label(tree.warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.amber)
            }
            Divider()
            VStack(spacing: 6) {
                field("Allocated", "\(stats.usage.allocated.formatted()) bytes")
                field("Logical", "\(stats.usage.logical.formatted()) bytes")
                field("Regular files counted", stats.files.formatted())
                field("Folders found inside selection", stats.folders.formatted())
            }
            Divider()
            VStack(spacing: 6) {
                field("Additional hard links", stats.hardLinks.formatted())
                field("Symbolic links", stats.symlinks.formatted())
                field("Other mounted filesystems", stats.mounts.formatted())
                field("Revisited folders", stats.revisited.formatted())
                field("Special files", stats.special.formatted())
            }
            Text("Excluded entries contribute no bytes. Scan a skipped volume separately to see its contents.").font(.callout).foregroundStyle(.secondary)
            if stats.grouped > 0 {
                Text("\(stats.grouped.formatted()) entries are grouped to conserve memory. Their measured sizes are included. Scan a smaller folder for more detail.").font(.callout)
            }
            if !tree.issues.isEmpty {
                Text("Errors (\(stats.issues.formatted())) · first per row").font(.headline)
                let reasons = stats.errorCounts.keys.sorted().map { "\($0) × \(stats.errorCounts[$0] ?? 0)" }.joined(separator: "  ·  ")
                Text(reasons).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(reasons)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(tree.issues, id: \.self) { id in
                            Button {
                                model.reportOpen = false
                                model.visit(id)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tree.url(id).path).lineLimit(1).truncationMode(.middle)
                                    Text(tree.detail(id)).foregroundStyle(Color.amber)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(tree.url(id).path)
                        }
                    }
                }.frame(height: 124)
            }
        }
        .padding(24).frame(width: 510).fixedSize(horizontal: false, vertical: true)
    }
}
