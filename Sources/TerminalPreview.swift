import Foundation

// The preview panel: which files are open in it, and how it is drawn.

struct PreviewTab: Equatable {
    var url: URL
    var note: String? = nil   // Said in place of a file that is not read.
    var kept = false
    var scroll = 0
    var page = 0
}

// Like an editor's preview tab: one unkept tab follows the selection, and
// keeping it (Return) leaves it open while the selection moves on.
struct PreviewTabs: Equatable {
    private(set) var tabs = [PreviewTab]()
    private(set) var active = 0

    var isOpen: Bool { !tabs.isEmpty }
    var current: PreviewTab? { tabs.indices.contains(active) ? tabs[active] : nil }

    mutating func follow(_ url: URL, note: String?) {
        if let index = tabs.firstIndex(where: { $0.url == url }) {
            active = index
            tabs[index].note = note
        } else if let index = tabs.firstIndex(where: { !$0.kept }) {
            tabs[index] = PreviewTab(url: url, note: note)
            active = index
        } else {
            tabs.append(PreviewTab(url: url, note: note))
            active = tabs.count - 1
        }
    }
    mutating func keep() {
        if tabs.indices.contains(active) { tabs[active].kept = true }
    }
    mutating func cycle(_ delta: Int) {
        if isOpen { active = (active + delta + tabs.count) % tabs.count }
    }
    mutating func select(_ index: Int) {
        if tabs.indices.contains(index) { active = index }
    }
    mutating func close(_ index: Int) {
        guard tabs.indices.contains(index) else { return }
        tabs.remove(at: index)
        if active > index || active >= tabs.count { active = max(0, active - 1) }
    }
    mutating func closeAll() {
        tabs = []
        active = 0
    }
    mutating func scroll(by delta: Int, limit: Int) {
        guard tabs.indices.contains(active) else { return }
        tabs[active].scroll = max(0, min(limit, tabs[active].scroll + delta))
    }
    mutating func turn(_ delta: Int, pages: Int) {
        guard tabs.indices.contains(active) else { return }
        tabs[active].page = max(0, min(pages - 1, tabs[active].page + delta))
    }
}

// What the panel has to show, already loaded.
struct PreviewView {
    var tabs: PreviewTabs
    var content: PreviewContent?   // Nil while loading.
    var graphics = false
    var cell = CellSize()
    var zoomed = false
    var inline = false   // Under the list, as a look at the selection.
}

// Where the terminal should draw the real picture, over the blank cells.
struct PicturePlace: Equatable {
    var column: Int
    var row: Int
    var columns: Int
    var rows: Int
    var byWidth: Bool
}

struct PreviewPanel {
    struct TabHit: Equatable {
        let columns: Range<Int>   // Within the panel.
        let close: Int            // The column of its ×.
    }
    var lines = [String]()        // Exactly `height` lines of `width` columns.
    var hits = [TabHit]()
    var picture: PicturePlace?    // Relative to the panel.
    var maxScroll = 0

    static let header = 2         // Tab bar and metadata.

    init(_ view: PreviewView, width: Int, height: Int, palette: TerminalPalette) {
        // Still one line per row, which is what the screen reads.
        guard width > 0, height > 0 else {
            lines = Array(repeating: "", count: max(0, height))
            return
        }
        let blank = String(repeating: " ", count: width)
        var bar = ""
        var used = 0
        // With many tabs, start late enough to reach the active one.
        let slot = max(8, min(28, width / max(1, view.tabs.tabs.count)))
        let visible = max(1, width / slot)
        let first = max(0, view.tabs.active - visible + 1)
        hits = Array(repeating: TabHit(columns: 0..<0, close: -1), count: view.tabs.tabs.count)
        for (index, tab) in view.tabs.tabs.enumerated().dropFirst(first) {
            let room = min(slot - 1, width - used - 1)
            guard room >= 6 else { break }
            let name = TerminalText.clean(tab.url.lastPathComponent)
            let length = min(room - 4, TerminalText.width(name))
            // A look at the selection is not a tab yet, so has nothing to close.
            if view.inline {
                bar = "\u{1B}[1m" + TerminalText.fit(name, min(width, TerminalText.width(name))) + "\u{1B}[0m"
                used = min(width, TerminalText.width(name))
                hits = []
                break
            }
            let label = " " + TerminalText.fit(name, length) + " × "
            let style = index == view.tabs.active ? "\u{1B}[7;1m" : "\u{1B}[2m"
            // An unkept tab is slanted: the next selection replaces it.
            bar += style + (tab.kept ? "" : "\u{1B}[3m") + label + "\u{1B}[0m "
            hits[index] = TabHit(columns: used..<(used + length + 4), close: used + length + 2)
            used += length + 5
        }
        lines.append(bar + String(repeating: " ", count: max(0, width - used)))
        lines.append("\u{1B}[2m" + TerminalText.fit(view.content?.meta ?? "Loading…", width) + "\u{1B}[0m")

        let room = max(0, height - Self.header)
        switch view.content?.body {
        case nil: break
        case .note(let note)?:
            lines += Array(repeating: blank, count: max(0, room / 2))
            let length = min(width, TerminalText.width(TerminalText.clean(note)))
            lines.append(String(repeating: " ", count: (width - length) / 2) + TerminalText.fit(note, width - (width - length) / 2))
        case .text(let text, let truncated)?:
            let digits = max(3, String(text.count).count)
            let total = text.count + (truncated ? 1 : 0)
            maxScroll = max(0, total - room)
            let top = min(maxScroll, view.tabs.current?.scroll ?? 0)
            for row in top..<min(total, top + room) {
                guard row < text.count else {
                    lines.append("\u{1B}[2m" + TerminalText.fit("… the rest is not shown", width) + "\u{1B}[0m")
                    continue
                }
                let number = TerminalText.fit(String(row + 1), digits, right: true)
                lines.append("\u{1B}[2m" + TerminalText.fit(number + "  ", min(width, digits + 2)) + "\u{1B}[0m"
                             + Self.paint(text[row], width - digits - 2, palette))
            }
        case .picture(let shown)?:
            let fit = TerminalGraphics.fit(width: shown.image.width, height: shown.image.height,
                                           columns: width, rows: room, cell: view.cell)
            guard room > 0 else { break }
            let left = view.inline ? 0 : (width - fit.columns) / 2
            let above = view.inline ? 0 : (room - fit.rows) / 2
            lines += Array(repeating: blank, count: above)
            if view.graphics {
                picture = PicturePlace(column: left, row: Self.header + above, columns: fit.columns,
                                       rows: fit.rows, byWidth: fit.byWidth)
            } else {
                lines += TerminalGraphics.blocks(shown.image, columns: fit.columns, rows: fit.rows, palette: palette)
                    .map { String(repeating: " ", count: left) + $0
                        + String(repeating: " ", count: width - left - fit.columns) }
            }
        }
        lines = Array(lines.prefix(height))
        while lines.count < height { lines.append(blank) }
    }

    private static func color(_ ink: Ink) -> UInt32? {
        switch ink {
        case .plain: nil
        case .comment: 0x7F848E
        case .string: 0x7AA553
        case .number: 0xD19A66
        case .keyword: 0x9570CE
        case .heading: 0x527FDB
        }
    }

    // One line of spans, cut or padded to exactly the width.
    private static func paint(_ spans: [Span], _ width: Int, _ palette: TerminalPalette) -> String {
        guard width > 0 else { return "" }
        var line = ""
        var used = 0
        let whole = spans.reduce(0) { $0 + TerminalText.width($1.text) }
        let limit = whole > width ? width - 1 : width
        for span in spans where used < limit {
            var text = ""
            for character in span.text {
                let size = TerminalText.width(String(character))
                if used + size > limit { used = limit; break }
                text.append(character)
                used += size
            }
            if let rgb = color(span.ink) {
                line += palette.code(rgb) + (span.ink == .heading ? "\u{1B}[1m" : "") + text + "\u{1B}[0m"
            } else {
                line += text
            }
        }
        if whole > width {
            line += "…"
            used += 1
        }
        // A wide character that did not fit can leave a column short.
        let shown = min(width, whole > width ? TerminalText.width(Self.strip(line)) : used)
        return line + String(repeating: " ", count: width - shown)
    }

    private static func strip(_ line: String) -> String {
        line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
    }
}
