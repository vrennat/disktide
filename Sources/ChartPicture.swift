import CoreGraphics
import CoreText
import Foundation

// The ring chart as a real picture, for terminals that draw them. It keeps the
// geometry of the block chart, so pointing and clicking work the same on both.
struct ChartPicture: Equatable {
    let columns: Int
    let rows: Int
    let cell: CellSize
    let highlight: Sector?
    let dim: Bool
    let label: [String]
    let sectors: [Sector]

    static func == (a: Self, b: Self) -> Bool {
        a.columns == b.columns && a.rows == b.rows && a.cell == b.cell && a.highlight == b.highlight
            && a.dim == b.dim && a.label == b.label && a.sectors == b.sectors
    }

    static let longest = 1280   // Pixels. Bigger costs more to send on every hover.

    func image(_ chart: TerminalChart) -> CGImage? {
        let full = (width: columns * cell.width, height: rows * cell.height)
        let scale = min(2, Double(Self.longest) / Double(max(1, full.width, full.height)))
        let width = Int(Double(full.width) * scale), height = Int(Double(full.height) * scale)
        guard width > 0, height > 0, let context = FilePreview.bitmap(width: width, height: height) else { return nil }
        let center = CGPoint(x: Double(width) / 2, y: Double(height) / 2)
        let radius = chart.radius * Double(cell.width) * scale
        let gap = max(1, 1.5 * scale)

        for (level, sectors) in chart.levels.enumerated() {
            let inner = radius * (Rings.hole + Double(level) * chart.rings.width)
            let outer = radius * (Rings.hole + Double(level + 1) * chart.rings.width)
            for (order, sector) in sectors {
                // Turns run clockwise from noon.
                let start = Double.pi / 2 - sector.start * 2 * .pi, end = Double.pi / 2 - sector.end * 2 * .pi
                let path = CGMutablePath()
                path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: true)
                path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: false)
                path.closeSubpath()
                context.setBlendMode(.normal)
                context.setFillColor(Self.color(chart.color(order: order, sector: sector, highlight: highlight, dim: dim)))
                context.addPath(path)
                context.fillPath()
                // A clear edge parts neighbours, unless it would erase the slice.
                guard (sector.end - sector.start) * 2 * .pi * inner > gap * 3 else { continue }
                context.setBlendMode(.clear)
                context.setLineWidth(gap)
                context.addPath(path)
                context.strokePath()
            }
        }

        // A disc of its own keeps the text readable on light and dark themes.
        context.setBlendMode(.normal)
        let hole = radius * Rings.hole - gap * 3
        guard hole > 0 else { return context.makeImage() }
        context.setFillColor(Self.color(0x1C1E24))
        context.fillEllipse(in: CGRect(x: center.x - hole, y: center.y - hole, width: hole * 2, height: hole * 2))
        draw(label, in: context, center: center, hole: hole)
        return context.makeImage()
    }

    private func draw(_ label: [String], in context: CGContext, center: CGPoint, hole: Double) {
        guard !label.isEmpty else { return }
        // The first line is the headline. Names longer than the hole are cut.
        let sizes = label.indices.map { hole * ($0 == 0 ? 0.22 : 0.12) }
        var y = center.y + sizes.reduce(0, +) * 0.75
        for (index, text) in label.enumerated() {
            let size = sizes[index]
            let font = CTFontCreateUIFontForLanguage(index == 0 ? .emphasizedSystem : .system, size, nil)!
            let attributes = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: Self.color(index == 0 ? 0xFFFFFF : 0x9AA0AC),
            ] as CFDictionary
            var line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes)!)
            let dots = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "…" as CFString, attributes)!)
            line = CTLineCreateTruncatedLine(line, hole * 1.7, .middle, dots) ?? line
            y -= size * 1.5
            context.textPosition = CGPoint(x: center.x - CTLineGetTypographicBounds(line, nil, nil, nil) / 2,
                                           y: y + size * 0.3)
            CTLineDraw(line, context)
        }
    }

    private static func color(_ rgb: UInt32) -> CGColor {
        CGColor(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                blue: Double(rgb & 255) / 255, alpha: 1)
    }
}
