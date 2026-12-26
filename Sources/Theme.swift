import AppKit
import SwiftUI

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255, opacity: 1)
    }

    static let sea = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.31, green: 0.84, blue: 0.79, alpha: 1)
        : NSColor(srgbRed: 0.025, green: 0.43, blue: 0.43, alpha: 1)
    })
    static let chartBG = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.09, green: 0.115, blue: 0.135, alpha: 1)
        : NSColor(srgbRed: 0.957, green: 0.970, blue: 0.979, alpha: 1)
    })
    static let panel = Color(nsColor: .controlBackgroundColor)
    static let line = Color(nsColor: .separatorColor).opacity(0.65)
    static let amber = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 1, green: 0.77, blue: 0.38, alpha: 1)
        : NSColor(srgbRed: 0.57, green: 0.31, blue: 0.02, alpha: 1)
    })

    static func branch(_ rank: Int) -> Color {
        let shades = BranchColors.shades
        return rank < 0 ? .secondary.opacity(0.52) : Color(rgb: shades[rank % shades.count])
    }
}

struct GlyphButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 14
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
                .frame(width: 28, height: 28)
                .background(.primary.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
        .onHover { hover = $0 }
    }
}

struct MeasurePicker: View {
    @ObservedObject var model: Explorer
    var body: some View {
        Picker("Size", selection: $model.measure) {
            ForEach(Measure.allCases, id: \.self) { metric in
                Text(metric.rawValue).tag(metric)
            }
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 180)
        .help("Switch between file blocks and file lengths")
    }
}

// Concentric arcs echo the usage map at app-icon sizes.
struct TideMark: View {
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 100
            context.scaleBy(x: s, y: s)
            let tile = Path(roundedRect: CGRect(x: 2, y: 2, width: 96, height: 96), cornerRadius: 24)
            context.clip(to: tile)
            context.fill(tile, with: .linearGradient(Gradient(colors: [Color(rgb: 0x194765), Color(rgb: 0x10263E)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 55, y: 94)))
            func arc(_ radius: Double, _ start: Double, _ end: Double, _ color: UInt32) {
                var path = Path()
                path.addArc(center: CGPoint(x: 50, y: 50), radius: radius,
                            startAngle: .degrees(start), endAngle: .degrees(end), clockwise: false)
                context.stroke(path, with: .color(Color(rgb: color)), style: StrokeStyle(lineWidth: 10, lineCap: .round))
            }
            arc(33, -90, 108, 0x4CD5C4)
            arc(33, 140, 228, 0x79A9FF)
            arc(17, -90, 12, 0xFFC387)
            arc(17, 65, 205, 0xF1FAFF)
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}
