import SwiftUI

struct Contents: View {
    let tree: DiskTree
    let focus: Int
    let selection: Int?
    let measure: Measure
    @Binding var rowHover: Int?
    let chartHover: Sector?
    let visit: (Int) -> Void
    let reveal: (Int) -> Void
    let inspectFolder: () -> Void

    var body: some View {
        let folder = tree.items[focus]
        let ids = folder.order(measure)
        VStack(spacing: 0) {
            HStack {
                Text("Contents").font(.system(size: 19, weight: .semibold))
                Text(ids.count.formatted()).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.secondary.opacity(0.10), in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 22).padding(.top, 23).padding(.bottom, 17)
            HStack(spacing: 10) {
                Text("Name")
                Spacer()
                Text("Share").frame(width: 53, alignment: .trailing)
                HStack(spacing: 4) {
                    Text(measure.rawValue)
                    Image(systemName: "arrow.down").font(.caption2.bold())
                }.frame(width: 89, alignment: .trailing)
                Color.clear.frame(width: 28, height: 1)
            }
            .font(.callout.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 22).padding(.bottom, 9)
            Divider()
            if ids.isEmpty {
                Spacer()
                Image(systemName: folder.unfinished ? "exclamationmark.triangle" : "folder")
                    .font(.system(size: 28)).foregroundStyle(.secondary)
                Text(folder.problem ?? (folder.unfinished ? "No entries scanned" : "Folder is empty"))
                    .font(.body.weight(.medium)).multilineTextAlignment(.center).padding()
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(0..<ids.count, id: \.self) { rank in
                                let id = ids[rank]
                                let item = tree.items[id]
                                let active = id == selection || chartHover?.branch == id
                                ContentRow(tree: tree, id: id, rank: rank, total: folder.usage[measure],
                                           measure: measure, active: active, hovered: rowHover == id,
                                           visit: { visit(id) }, reveal: { reveal(id) })
                                    .onHover { over in
                                        if over { rowHover = id }
                                        else if rowHover == id { rowHover = nil }
                                    }
                                    .contextMenu {
                                        if item.kind == .folder {
                                            Button("Open in DiskTide") { visit(id) }
                                        }
                                        Button(item.kind == .group ? "Show folder in Finder" : "Show in Finder") { reveal(id) }
                                    }
                                    .id(id)
                            }
                        }
                    }
                    .onAppear { if let selection { proxy.scrollTo(selection, anchor: .center) } }
                    .onChange(of: selection) { _, value in
                        if let value { proxy.scrollTo(value) }
                    }
                }
            }
            if let selection {
                let picked = tree.items[selection]
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(picked.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                        Spacer()
                        if picked.kind == .group && focus != 0 {
                            Button("Scan This Folder", action: inspectFolder)
                                .help("Start a separate scan of this folder, replacing the current results")
                        } else {
                            Button("Show in Finder") { reveal(selection) }
                        }
                        GlyphButton(symbol: "xmark", label: "Clear selection", size: 11) { visit(focus) }
                            .keyboardShortcut(.cancelAction)
                    }
                    if picked.kind == .group {
                        Text("Includes \(picked.grouped.formatted()) entries. Scan a smaller folder separately for individual names.")
                            .foregroundStyle(.secondary)
                    } else if picked.kind == .file {
                        Text("\(picked.usage.allocated.formatted()) bytes allocated  ·  \(picked.usage.logical.formatted()) bytes logical")
                            .textSelection(.enabled)
                    } else {
                        Text(tree.detail(selection)).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
                    }
                }
                .font(.callout).padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading).background(Color.chartBG)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.panel)
    }
}

private struct ContentRow: View {
    let tree: DiskTree
    let id: Int
    let rank: Int
    let total: Int64
    let measure: Measure
    let active: Bool
    let hovered: Bool
    let visit: () -> Void
    let reveal: () -> Void

    var body: some View {
        let item = tree.items[id]
        let bytes = item.usage[measure]
        let failed = item.issueCount > 0 || item.unfinished
        let noValue = item.kind.excluded || (failed && bytes == 0)
        let color: Color = bytes == 0 || Double(bytes) < Double(total) * Rings.smallest ? .secondary : .branch(rank)
        let label = tree.detail(id)
        HStack(spacing: 10) {
            Button(action: visit) {
                HStack(spacing: 10) {
                    Image(systemName: failed ? "exclamationmark.triangle.fill" :
                            item.kind == .group ? "square.stack.3d.up.fill" : item.kind == .folder ? "folder.fill" : item.kind.excluded ? "minus.circle" : "doc.fill")
                        .font(.system(size: 16)).foregroundStyle(failed ? Color.amber : color)
                        .frame(width: 21)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(item.name).truncationMode(.middle).fontWeight(.medium)
                            if item.kind == .folder {
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Text(label).font(.caption).truncationMode(.middle)
                            .foregroundStyle(failed ? Color.amber : .secondary)
                    }
                    Spacer(minLength: 0)
                    Text(noValue ? "—" : ByteText.share(bytes, of: total))
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 53, alignment: .trailing)
                    Text(noValue ? "—" : ByteText.short(bytes))
                        .fontWeight(.medium).monospacedDigit().minimumScaleFactor(0.8)
                        .frame(width: 89, alignment: .trailing)
                }
                .lineLimit(1).frame(height: 51).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(item.name)\n\(label)" + (noValue ? "" : "\n\(bytes.formatted()) bytes"))
            GlyphButton(symbol: "magnifyingglass", label: item.kind == .group ? "Show folder in Finder" : "Show \(item.name) in Finder", size: 13, action: reveal)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 22)
        .background(active ? color.opacity(0.14) : hovered ? Color.primary.opacity(0.045) : .clear)
        .overlay(alignment: .bottom) { Color.line.frame(height: 0.5).padding(.leading, 22) }
    }
}
