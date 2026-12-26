import SwiftUI

struct DiskChart: View {
    let tree: DiskTree
    let focus: Int
    let measure: Measure
    let selection: Int?
    let rowHover: Int?
    @Binding var hover: Sector?
    let visit: (Int) -> Void
    let back: () -> Void
    let canGoBack: Bool

    private func draw(_ context: inout GraphicsContext, size: CGSize, rings: Rings) {
        let radius = min(size.width, size.height) / 2
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let highlight = hover?.branch ?? rowHover ?? selection
        for level in 0..<rings.depth {
            let radiusHere = radius * (Rings.hole + (Double(level) + 0.5) * rings.width)
            let rect = CGRect(x: center.x - radiusHere, y: center.y - radiusHere,
                              width: radiusHere * 2, height: radiusHere * 2)
            context.stroke(Path(ellipseIn: rect), with: .color(.secondary.opacity(0.045)),
                           lineWidth: max(1, radius * rings.width - 3))
        }
        for sector in rings.sectors {
            let inside = radius * (Rings.hole + Double(sector.level) * rings.width) + 1.3
            let outside = inside + radius * rings.width - 2.6
            let a = (sector.start - 0.25) * 2 * Double.pi
            let b = (sector.end - 0.25) * 2 * Double.pi
            let gap = b - a > 2 * Double.pi - 0.000001 ? 0 : min(1.1, (b - a) * inside * 0.19)
            var path = Path()
            path.addArc(center: center, radius: outside,
                        startAngle: .radians(a + gap / outside),
                        endAngle: .radians(b - gap / outside), clockwise: false)
            path.addArc(center: center, radius: inside,
                        startAngle: .radians(b - gap / inside),
                        endAngle: .radians(a + gap / inside), clockwise: true)
            path.closeSubpath()
            let active = sector == hover || (hover == nil && sector.id == highlight)
            let faded = highlight != nil && highlight != focus && highlight != sector.branch
            let alpha = active ? 1.0 : (1.0 - Double(sector.level) * 0.13) * (faded ? 0.40 : 1.0)
            context.fill(path, with: .color(Color.branch(sector.rank).opacity(alpha)))
            if active { context.stroke(path, with: .color(.primary.opacity(0.6)), lineWidth: 1.5) }
        }
    }

    var body: some View {
        let rings = Rings(tree: tree, focus: focus, measure: measure)
        let item = tree.items[focus]
        let id = hover?.id ?? rowHover ?? selection ?? focus
        let current = tree.items[id]
        let grouped = hover?.grouped == true
        let count = current.usage[measure]
        VStack(spacing: 18) {
            GeometryReader { proxy in
                let side = min(proxy.size.height, proxy.size.width)
                let r = side / 2
                let hole = side * Rings.hole
                ZStack {
                    Canvas { context, size in draw(&context, size: size, rings: rings) }
                        .contentShape(Circle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let pt):
                                let hit = rings.hit(x: pt.x / r - 1, y: pt.y / r - 1)
                                if hit != hover { hover = hit }
                            case .ended: hover = nil
                            }
                        }
                        .gesture(SpatialTapGesture().onEnded { tap in
                            if let hit = rings.hit(x: tap.location.x / r - 1, y: tap.location.y / r - 1),
                               !hit.grouped || hit.id != focus {
                                hover = nil
                                visit(hit.id)
                            }
                        })
                        .accessibilityLabel("Usage by folder depth. Each ring shows the next level. All entries are available in Contents.")
                    VStack(spacing: 4) {
                        Text(grouped ? "Smaller items" : current.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary).truncationMode(.middle)
                        Text(grouped ? ByteText.share(Int64(((hover?.end ?? 0) - (hover?.start ?? 0)) * 1e6), of: 1_000_000)
                             : current.kind.excluded || ((current.unfinished || current.issueCount > 0) && count == 0) ? "—" : ByteText.short(count))
                            .font(.system(size: min(28, hole * 0.17), weight: .semibold, design: .rounded))
                            .minimumScaleFactor(0.65).monospacedDigit()
                        if id != focus && !grouped {
                            Text(ByteText.share(count, of: item.usage[measure]))
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        } else if canGoBack {
                            Button(action: back) { Label("Back", systemImage: "arrow.uturn.backward") }
                                .buttonStyle(.plain).foregroundStyle(Color.sea).font(.callout)
                        } else {
                            Text(tree.partial ? "Partial" : measure.rawValue)
                                .font(.callout).foregroundStyle(tree.partial ? Color.amber : .secondary)
                        }
                    }
                    .lineLimit(1).frame(width: hole * 0.86)
                }
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .aspectRatio(1, contentMode: .fit)
            VStack(spacing: 5) {
                if grouped {
                    Text("Smaller items").fontWeight(.medium)
                    Text("Select an individual entry in Contents.").foregroundStyle(.secondary)
                } else if id == focus && (item.unfinished || item.issueCount > 0) {
                    Text(tree.detail(focus)).fontWeight(.medium).foregroundStyle(Color.amber)
                    Text("Only the files measured here are included.").foregroundStyle(.secondary)
                } else if item.usage[measure] == 0 {
                    Text(item.children.isEmpty ? "Empty folder" : "No measured bytes")
                        .fontWeight(.medium).lineLimit(1)
                    Text("Only counted file bytes appear on the map.")
                        .foregroundStyle(.secondary)
                } else if id != focus {
                    Text(current.name).fontWeight(.medium).truncationMode(.middle)
                    Text(tree.detail(id)).foregroundStyle(.secondary).truncationMode(.middle)
                } else {
                    Text("Explore the rings").fontWeight(.medium)
                    Text("Each ring outward shows another level.").foregroundStyle(.secondary)
                }
            }.font(.callout).lineLimit(1).frame(maxWidth: .infinity, minHeight: 38)
        }
    }
}
