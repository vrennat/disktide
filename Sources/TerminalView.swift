import Foundation

// Pure drawing for --tui: state and a terminal size in, lines of text out.

struct TerminalState {
    var tree: DiskTree
    var navigation = Navigation()
    var measure = Measure.allocated
    var cursor = 0
    var scroll = 0
    var picked: Int?   // A file clicked in the chart, at any depth.
    var preview = PreviewTabs()

    var ids: [Int] { tree.items[navigation.current].order(measure) }
    var selected: Int? { ids.indices.contains(cursor) ? ids[cursor] : nil }

    mutating func move(_ delta: Int) {
        cursor = max(0, min(ids.count - 1, cursor + delta))
        picked = nil
    }
    // A click opens a folder and selects anything else.
    mutating func click(_ target: TerminalTarget) {
        switch target {
        case .hole: back()
        case .slice(let sector) where tree.items[sector.id].kind == .folder: open(sector.id)
        case .slice(let sector):
            if let row = ids.firstIndex(of: sector.id) { cursor = row }
            picked = sector.id
        case .row(let id) where tree.items[id].kind == .folder: open(id)
        case .row(let id):
            if let row = ids.firstIndex(of: id) { move(row - cursor) }
        case .tab, .closeTab, .preview: break
        }
    }
    mutating func open(_ id: Int) {
        guard tree.items[id].kind == .folder, id != navigation.current else { return }
        navigation.visit(id, in: tree)
        picked = nil
        cursor = 0
        scroll = 0
    }
    mutating func back() {
        guard navigation.canGoBack else { return }
        let from = navigation.current
        navigation.back()
        picked = nil
        // A jump across rings lands on the ancestor row that leads back down.
        let trail = tree.trail(from)
        cursor = ids.firstIndex(where: trail.contains) ?? 0
        scroll = 0
    }
    // The preview shows whatever is selected, without reading anything that
    // the scan did not count as a file.
    mutating func followSelection() {
        guard let id = picked ?? selected else { return }
        let item = tree.items[id]
        let note: String? = switch item.kind {
        case .file, .duplicate: nil
        case .folder: "Folder · \(tree.detail(id)). Return opens it."
        default: tree.detail(id)
        }
        preview.follow(tree.url(id), note: note)
    }
    mutating func toggleMeasure() {
        let keep = selected
        measure = measure == .allocated ? .logical : .allocated
        picked = nil
        cursor = keep.flatMap(ids.firstIndex(of:)) ?? 0
    }
}

enum TerminalText {
    // File names are untrusted: control characters must never reach the terminal.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: "?"
            default: $0
            }
        }))
    }

    private static func width(_ c: Character) -> Int {
        guard let first = c.unicodeScalars.first else { return 0 }
        if first.properties.isEmojiPresentation { return 2 }
        return max(0, Int(wcwidth(wchar_t(first.value))))
    }

    static func width(_ text: String) -> Int { text.reduce(0) { $0 + width($1) } }

    static func age(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60) min ago" }
        if seconds < 86400 { return "\(seconds / 3600) h ago" }
        return "\(seconds / 86400) d ago"
    }

    // Truncate or pad to exactly the given number of columns.
    static func fit(_ text: String, _ columns: Int, right: Bool = false) -> String {
        guard columns > 0 else { return "" }
        var result = clean(text)
        var used = width(result)
        if used > columns {
            var cut = ""
            used = 1
            for c in result {
                if used + width(c) > columns { break }
                cut.append(c)
                used += width(c)
            }
            result = cut + "…"
        }
        let pad = String(repeating: " ", count: columns - used)
        return right ? pad + result : result + pad
    }
}

struct TerminalPalette {
    var truecolor = true
    static let gray: UInt32 = 0x777777

    func code(_ rgb: UInt32, background: Bool = false) -> String {
        let r = Int(rgb >> 16), g = Int((rgb >> 8) & 255), b = Int(rgb & 255)
        let lead = background ? 48 : 38
        if truecolor { return "\u{1B}[\(lead);2;\(r);\(g);\(b)m" }
        func cube(_ v: Int) -> Int { v < 48 ? 0 : v < 115 ? 1 : (v - 35) / 40 }
        return "\u{1B}[\(lead);5;\(16 + 36 * cube(r) + 6 * cube(g) + cube(b))m"
    }

    static func shade(_ rgb: UInt32, _ factor: Double) -> UInt32 {
        func scale(_ v: UInt32) -> UInt32 { UInt32(min(255, Double(v) * factor)) }
        return scale(rgb >> 16) << 16 | scale((rgb >> 8) & 255) << 8 | scale(rgb & 255)
    }
}

// The chart occupies columns x rows cells; each cell is two square pixels.
struct TerminalChart {
    let columns: Int
    let rows: Int
    let rings: Rings
    private let levels: [[(order: Int, sector: Sector)]]

    init(columns: Int, rows: Int, rings: Rings) {
        self.columns = columns
        self.rows = rows
        self.rings = rings
        var levels = Array(repeating: [(order: Int, sector: Sector)](), count: Rings.levels)
        for sector in rings.sectors {
            levels[sector.level].append((levels[sector.level].count, sector))
        }
        self.levels = levels
    }

    private var radius: Double { Double(min(columns, rows * 2)) / 2 }

    // Sectors on one level are in angle order, so binary search them.
    private func find(px: Int, py: Int) -> (order: Int, sector: Sector)? {
        let x = (Double(px) + 0.5 - Double(columns) / 2) / radius
        let y = (Double(py) + 0.5 - Double(rows)) / radius
        let r = hypot(x, y)
        guard r >= Rings.hole, r < 1 else { return nil }
        let level = levels[min(Rings.levels - 1, Int((r - Rings.hole) / rings.width))]
        let raw = atan2(x, -y) / (2 * Double.pi)
        let turn = raw < 0 ? raw + 1 : raw
        var low = 0, high = level.count
        while low < high {
            let mid = (low + high) / 2
            if level[mid].sector.end <= turn { low = mid + 1 } else { high = mid }
        }
        guard low < level.count, turn >= level[low].sector.start else { return nil }
        return level[low]
    }

    // A click covers both half-cell pixels.
    func hit(column: Int, row: Int) -> Sector? {
        guard (0..<columns).contains(column), (0..<rows).contains(row) else { return nil }
        return (find(px: column, py: row * 2) ?? find(px: column, py: row * 2 + 1))?.sector
    }

    func inHole(column: Int, row: Int) -> Bool {
        hypot(Double(column) + 0.5 - Double(columns) / 2, Double(row * 2 + 1 - rows)) < radius * Rings.hole
    }

    func sector(_ id: Int) -> Sector? { rings.sectors.first { !$0.grouped && $0.id == id } }

    func lines(highlight focused: Sector?, dim: Bool, palette: TerminalPalette, label: [String]) -> [String] {
        func color(_ px: Int, _ py: Int) -> UInt32? {
            guard let (order, sector) = find(px: px, py: py) else { return nil }
            let base = sector.rank < 0 ? TerminalPalette.gray
                : BranchColors.shades[sector.rank % BranchColors.shades.count]
            var factor = (1.0 - Double(sector.level) * 0.09) * (order % 2 == 0 ? 1.0 : 0.84)
            if let focused {
                if sector == focused { factor = 1.4 }
                else if dim && sector.branch != focused.branch { factor *= 0.65 }
            }
            return TerminalPalette.shade(base, factor)
        }
        let hole = max(0, Int(radius * Rings.hole * 2) - 2)
        let top = rows / 2 - label.count / 2
        return (0..<rows).map { row in
            var line = "\u{1B}[0m"
            var column = 0
            var fg: UInt32?, bg: UInt32?   // What the terminal currently has set.
            // Escape codes are most of a frame, so send only what changes.
            func put(_ glyph: String, _ front: UInt32?, _ back: UInt32?) {
                if back == nil && bg != nil { line += "\u{1B}[49m"; bg = nil }
                if let front, front != fg { line += palette.code(front); fg = front }
                if let back, back != bg { line += palette.code(back, background: true); bg = back }
                line += glyph
            }
            let text = label.indices.contains(row - top) && hole > 0 ? label[row - top] : nil
            let textWidth = text.map { min(hole, TerminalText.width($0)) } ?? 0
            let textStart = (columns - textWidth) / 2
            while column < columns {
                if let text, textWidth > 0, column == textStart {
                    line += "\u{1B}[0;1m" + TerminalText.fit(text, textWidth) + "\u{1B}[0m"
                    fg = nil
                    bg = nil
                    column += textWidth
                    continue
                }
                switch (color(column, row * 2), color(column, row * 2 + 1)) {
                case (nil, nil): put(" ", nil, nil)
                case (let a?, nil): put("▀", a, nil)
                case (nil, let b?): put("▄", b, nil)
                case (let a?, let b?) where a == b: put(" ", nil, a)
                case (let a?, let b?): put("▀", a, b)
                }
                column += 1
            }
            return line + "\u{1B}[0m"
        }
    }
}

enum TerminalTarget: Equatable {
    case slice(Sector)
    case row(Int)   // An item in the list.
    case hole       // The middle of the chart, which goes back up.
    case tab(Int), closeTab(Int)
    case preview    // Anywhere else in the preview panel.
}

// What is under each cell. Hover and click both ask here, so they always agree.
struct TerminalLayout {
    static let top = 2
    let chart: TerminalChart?   // Drawn at column 0, row `top`.
    let listColumn: Int
    let rows: [Int]             // Items in view, from row `top` down.
    var panel: (column: Int, hits: [PreviewPanel.TabHit])? = nil

    func target(column: Int, row: Int) -> TerminalTarget? {
        let line = row - Self.top
        if let panel, column >= panel.column, line >= 0 {
            let x = column - panel.column
            guard line == 0, let index = panel.hits.firstIndex(where: { $0.columns.contains(x) }) else { return .preview }
            return x == panel.hits[index].close ? .closeTab(index) : .tab(index)
        }
        if let chart, column < chart.columns {
            if let sector = chart.hit(column: column, row: line) { return .slice(sector) }
            return chart.inHole(column: column, row: line) ? .hole : nil
        }
        guard column >= listColumn, rows.indices.contains(line) else { return nil }
        return .row(rows[line])
    }
}

struct TerminalScreen {
    let lines: [String]
    let layout: TerminalLayout
    let hover: TerminalTarget?
    var picture: PicturePlace? = nil   // In screen cells.
    var maxScroll = 0                  // Of the preview.

    init(_ state: inout TerminalState, width: Int, height: Int, palette: TerminalPalette,
         status: String? = nil, age: String? = nil, pointer: (column: Int, row: Int)? = nil,
         preview shownPanel: PreviewView? = nil) {
        let tree = state.tree
        let focus = state.navigation.current
        let folder = tree.items[focus]
        let ids = state.ids
        let picked = state.picked
        state.move(0)
        state.picked = picked
        let body = max(0, height - 4)
        state.scroll = max(0, min(state.scroll, ids.count - body, state.cursor))
        if state.cursor >= state.scroll + body { state.scroll = state.cursor - body + 1 }

        // The preview takes the chart's room and goes to the right of the list.
        // Too narrow for both, or zoomed, it takes the whole width.
        let split = shownPanel.map { !$0.zoomed && width >= 72 } ?? false
        let sideList = split ? max(30, min(60, width * 32 / 100)) : 0
        let panelColumn = shownPanel == nil ? width : split ? sideList + 2 : 0
        let panel = shownPanel.map { PreviewPanel($0, width: width - panelColumn, height: body, palette: palette) }
        let chartWidth = shownPanel == nil && width >= 72 && body >= 8 ? min(width * 55 / 100, body * 2) : 0
        let chart = chartWidth > 0
            ? TerminalChart(columns: chartWidth, rows: body,
                            rings: Rings(tree: tree, focus: focus, measure: state.measure))
            : nil
        let listColumn = chart == nil ? 0 : chartWidth + 2
        let listWidth = shownPanel == nil ? max(0, width - listColumn) : sideList
        var layout = TerminalLayout(chart: chart, listColumn: listColumn,
                                    rows: listWidth > 0 ? Array(ids.dropFirst(state.scroll).prefix(body)) : [])
        if let panel { layout.panel = (panelColumn, panel.hits) }
        let hover = pointer.flatMap { layout.target(column: $0.column, row: $0.row) }

        let total = folder.usage[state.measure]
        func size(_ item: Item) -> (share: String, bytes: String) {
            let bytes = item.usage[state.measure]
            if item.kind.excluded || ((item.issueCount > 0 || item.unfinished) && bytes == 0) { return ("—", "—") }
            return (ByteText.share(bytes, of: total), ByteText.short(bytes))
        }
        func path(_ id: Int) -> String {
            tree.trail(id).drop { $0 != focus }.dropFirst().map { tree.items[$0].name }.joined(separator: "/")
        }
        func describe(_ id: Int) -> String { path(id) + " · " + size(tree.items[id]).bytes + " · " + tree.detail(id) }

        // Hover previews an item everywhere at once: its slice, its row, the
        // middle of the chart and the detail line. The selection stays put.
        var highlight = (picked ?? state.selected).flatMap { chart?.sector($0) }
        func title(_ id: Int) -> [String] {
            let shown = size(tree.items[id])
            return [tree.items[id].name, shown.bytes, shown.share]
        }
        var label = picked.map(title) ?? [ByteText.short(folder.usage[state.measure]), state.measure.rawValue]
        var hoverRow: Int?
        var hoverDetail: String?
        func preview(_ id: Int) {
            highlight = chart?.sector(id)
            label = title(id)
            hoverDetail = describe(id)
        }
        switch hover {
        case .slice(let sector)?:
            hoverRow = sector.branch
            guard sector.grouped else { preview(sector.id); break }
            let share = sector.end - sector.start
            highlight = sector
            label = ["Smaller items", ByteText.short(Int64(share * Double(total))),
                     ByteText.share(Int64(share * 1e6), of: 1_000_000)]
            hoverDetail = (sector.id == focus ? "" : path(sector.id) + " · ") + "Items too small to draw separately"
        case .row(let id)?:
            hoverRow = id
            preview(id)
        case .hole? where state.navigation.canGoBack: label.append("click to go back")
        case .hole?, .tab?, .closeTab?, .preview?, nil: break
        }
        // A row is always selected, so only pointing at something fades the rest.
        let drawn = chart?.lines(highlight: highlight, dim: hoverDetail != nil || picked != nil, palette: palette,
                                 label: label.map(TerminalText.clean)) ?? []

        var lines = [
            "\u{1B}[1m" + TerminalText.fit(tree.url(focus).path, width) + "\u{1B}[0m",
            "\u{1B}[2m" + TerminalText.fit(
                "\(ByteText.short(folder.usage[state.measure])) \(state.measure.rawValue.lowercased())"
                + " · \(ids.count.formatted()) " + (ids.count == 1 ? "item" : "items")
                + (age.map { " · scanned \($0), r rescans" } ?? "")
                + (tree.partial ? " · PARTIAL (\(tree.stats.issues) unreadable)" : ""), width) + "\u{1B}[0m",
        ]
        for row in 0..<body {
            var line = chart == nil ? "" : drawn[row] + "  "
            let index = state.scroll + row
            if listWidth == 0 {
            } else if ids.indices.contains(index) {
                let id = ids[index]
                let item = tree.items[id]
                let bytes = item.usage[state.measure]
                let name = item.name + (item.kind == .folder ? "/" : "")
                    + (item.issueCount > 0 || item.unfinished ? " !" : "")
                let shown = size(item)
                let numbers = TerminalText.fit(shown.share, 6, right: true) + TerminalText.fit(shown.bytes, 9, right: true)
                let small = bytes == 0 || Double(bytes) < Double(total) * Rings.smallest
                let color = small ? TerminalPalette.gray : BranchColors.shades[index % BranchColors.shades.count]
                let dot = palette.code(color) + "■\u{1B}[0m "
                let text = TerminalText.fit(name, listWidth - 2 - 15) + numbers
                // White on a dark tint of the slice's own color reads on any theme.
                let style = index == state.cursor ? "\u{1B}[7m" : id == hoverRow
                    ? palette.code(TerminalPalette.shade(color, 0.55), background: true) + palette.code(0xFFFFFF) : ""
                line += dot + style + text + (style.isEmpty ? "" : "\u{1B}[0m")
            } else if row == 0 && ids.isEmpty {
                line += TerminalText.fit(folder.problem ?? "Folder is empty", listWidth)
            }
            if let panel {
                // Pad short list rows so the panel starts in its column.
                if split {
                    let used = ids.indices.contains(index) ? sideList
                        : row == 0 && ids.isEmpty ? sideList : 0
                    line += String(repeating: " ", count: panelColumn - used)
                }
                line += panel.lines[row]
            }
            lines.append(line)
        }
        let detail = hoverDetail ?? status ?? (picked ?? state.selected).map(describe) ?? ""
        lines.append("\u{1B}[2m" + TerminalText.fit(detail, width) + "\u{1B}[0m")
        lines.append("\u{1B}[2m" + TerminalText.fit(shownPanel == nil
            ? "↑↓ select  ⏎/→ open  ← back  space preview  m size  o Finder  r rescan  q quit"
            : "esc close · f show in Finder · c copy path · p show path · O open · ←/→ tabs · ⏎ keep · z zoom", width)
            + "\u{1B}[0m")
        self.lines = Array(lines.prefix(max(0, height)))
        self.layout = layout
        self.hover = hover
        if let panel {
            maxScroll = panel.maxScroll
            picture = panel.picture
            picture?.column += panelColumn
            picture?.row += TerminalLayout.top
        }
    }
}
