import SwiftUI

struct WindowView: View {
    @ObservedObject var model: Explorer

    var body: some View {
        VStack(spacing: 0) {
            if let tree = model.tree {
                LocationBar(tree: tree, model: model)
                Divider()
                if tree.partial {
                    Button { model.reportOpen = true } label: {
                        HStack {
                            Label(tree.warning, systemImage: "exclamationmark.triangle.fill").lineLimit(1)
                            Spacer()
                            Text("View report").fontWeight(.medium)
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .foregroundStyle(Color.amber).background(Color.orange.opacity(0.11))
                    }.buttonStyle(.plain)
                    Divider()
                }
                Browser(tree: tree, model: model)
                    .id("\(model.navigation.current)-\(model.measure.rawValue)")
                Divider()
                HStack(spacing: 10) {
                    Circle().fill(tree.partial ? Color.orange : .sea).frame(width: 7, height: 7)
                    Text(tree.outcome).fontWeight(.medium)
                    Text(model.duration).monospacedDigit().foregroundStyle(.secondary)
                    Text("·")
                    Text("\(tree.stats.entries.formatted()) entries")
                    Text("·")
                    Text("\(tree.stats.excluded.formatted()) skipped")
                    if tree.stats.grouped > 0 {
                        Text("·  \(tree.stats.grouped.formatted()) summarized")
                            .help("Totals include these entries. Scan a smaller folder to see their names.")
                    }
                    Spacer()
                    if tree.stats.grouped == 0 {
                        Text("Sizes don’t predict space freed.").foregroundStyle(.secondary)
                    }
                    Button("Scan Report…") { model.reportOpen = true }
                }
                .font(.callout).padding(.horizontal, 20).frame(height: 42)
                .sheet(isPresented: $model.reportOpen) { ScanReport(tree: tree, model: model) }
            } else if let progress = model.progress {
                Scanning(progress: progress, model: model)
            } else {
                Welcome(model: model)
            }
        }
        .frame(minWidth: 890, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .background(Color.chartBG)
        .tint(.sea)
    }
}

private struct Welcome: View {
    @ObservedObject var model: Explorer
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            TideMark().frame(width: 94, height: 94).shadow(color: .black.opacity(0.15), radius: 8, y: 5)
            Text("DiskTide").font(.system(size: 34, weight: .bold, design: .rounded)).padding(.top, 19)
            Text("See what’s taking up space.").font(.system(size: 18, weight: .medium)).padding(.top, 9)
            Text("Choose a folder or volume to explore its files by size.")
                .font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 6)
            Button(action: model.choose) {
                Label("Choose Folder or Volume…", systemImage: "folder")
                    .font(.body.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 3)
            }
            .controlSize(.large).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .padding(.top, 27)
            Text("Press ⇧⌘C in the chooser to see mounted volumes.")
                .foregroundStyle(.secondary).font(.callout).padding(.top, 13)
            Button(action: model.scanData) {
                Label("Scan Startup Data", systemImage: "internaldrive")
            }.buttonStyle(.link).padding(.top, 21)
            Text("Includes users and apps on the Data volume. Other volumes stay separate.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 5)
            Spacer()
            Label("Read-only scan  ·  File contents stay closed", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 25)
        }
    }
}

struct Scanning: View {
    let progress: ProgressInfo
    @ObservedObject var model: Explorer
    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.regular)
            Text(model.stopping ? "Finishing partial scan…" : "Scanning \(model.location?.lastPathComponent ?? "")")
                .font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(ByteText.short(progress.usage[model.measure]))
                .font(.system(size: 42, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Color.sea)
            Text("\(model.measure.rawValue)  ·  \(progress.entries.formatted()) entries  ·  \(progress.excluded.formatted()) skipped  ·  \(model.duration)")
                .monospacedDigit()
            if !progress.leaders.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Largest so far").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(progress.leaders.indices, id: \.self) { index in
                        let entry = progress.leaders[index]
                        let bytes = entry.usage[model.measure]
                        HStack(spacing: 10) {
                            Circle().fill(Color.branch(index)).frame(width: 8, height: 8)
                            Text(entry.name).lineLimit(1).truncationMode(.middle)
                            if entry.ongoing {
                                Text("Scanning").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            GeometryReader { geo in
                                Capsule().fill(Color.branch(index))
                                    .frame(width: geo.size.width * CGFloat(bytes) /
                                        CGFloat(max(1, progress.usage[model.measure])))
                            }
                            .frame(width: 84, height: 5)
                            .background(.secondary.opacity(0.12), in: Capsule())
                            Text(ByteText.short(bytes)).monospacedDigit().frame(width: 80, alignment: .trailing)
                        }.frame(height: 20)
                    }
                }
                .padding(15).background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
                .frame(height: 192, alignment: .top)
            }
            Text(progress.current.isEmpty ? "Opening folder…" : progress.current)
                .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).font(.callout)
            if progress.issues > 0 {
                Label("\(progress.issues.formatted()) scan errors", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.amber)
            }
            Button("Cancel Scan", action: model.cancel)
                .controlSize(.large).keyboardShortcut(.cancelAction).disabled(model.stopping).padding(.top, 9)
            Text("Sizes are partial. Cancelling keeps the results so far.").font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: 480)
    }
}

private struct LocationBar: View {
    let tree: DiskTree
    @ObservedObject var model: Explorer
    var body: some View {
        let path = tree.trail(model.navigation.current)
        HStack(spacing: 10) {
            GlyphButton(symbol: "chevron.left", label: "Back", action: model.back)
                .disabled(!model.navigation.canGoBack)
            if path.count > 3 {
                Menu {
                    ForEach(Array(path.dropLast(2)), id: \.self) { id in
                        Button(tree.items[id].name) { model.visit(id) }
                    }
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).fixedSize()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            }
            ForEach(Array(path.suffix(path.count > 3 ? 2 : 3)), id: \.self) { id in
                if id != path.last {
                    Button(tree.items[id].name) { model.visit(id) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(tree.url(id).path)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                } else {
                    Text(tree.items[id].name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        .help(tree.url(id).path)
                }
            }
            Spacer(minLength: 8)
            MeasurePicker(model: model)
            GlyphButton(symbol: "info.circle", label: "How sizes are calculated") { model.guideOpen.toggle() }
                .popover(isPresented: $model.guideOpen, arrowEdge: .bottom) { SizeGuide() }
            Divider().frame(height: 20)
            GlyphButton(symbol: "arrow.clockwise", label: "Rescan \(tree.root.path)", action: model.rescan)
            Button(action: model.choose) { Label("Choose…", systemImage: "folder") }
                .controlSize(.large)
                .help("Choose a folder or volume")
        }
        .padding(.horizontal, 17).frame(height: 58).background(.regularMaterial)
    }
}

private struct Browser: View {
    let tree: DiskTree
    @ObservedObject var model: Explorer
    @State private var rowHover: Int?
    @State private var chartHover: Sector?

    var body: some View {
        let focus = model.navigation.current
        let selection = model.navigation.selection
        let item = tree.items[focus]
        GeometryReader { proxy in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.system(size: 24, weight: .semibold)).lineLimit(1)
                                .truncationMode(.middle)
                            Text(tree.url(focus).path).foregroundStyle(.secondary)
                                .font(.callout).lineLimit(1).truncationMode(.middle)
                                .help(tree.url(focus).path)
                        }
                        Spacer()
                        GlyphButton(symbol: "folder", label: "Show current folder in Finder", size: 16) {
                            model.reveal(focus)
                        }
                    }
                    .padding(.horizontal, 27).padding(.top, 21)
                    DiskChart(tree: tree, focus: focus, measure: model.measure, selection: selection,
                              rowHover: rowHover, hover: $chartHover, visit: model.visit, back: model.back,
                              canGoBack: model.navigation.canGoBack)
                        .padding(.horizontal, 32).padding(.vertical, 22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: min(proxy.size.width * 0.515, proxy.size.width - 425))
                Divider()
                Contents(tree: tree, focus: focus, selection: selection, measure: model.measure,
                         rowHover: $rowHover, chartHover: chartHover, visit: model.visit, reveal: model.reveal,
                         inspectFolder: { model.start(tree.url(focus)) })
            }
        }
    }
}
