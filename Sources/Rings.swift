import Foundation

// Angles are in turns, clockwise from noon. Colors identify direct children.
struct Sector: Equatable {
    let id: Int
    let branch: Int
    let rank: Int
    let level: Int
    let start: Double
    let end: Double
    let grouped: Bool
}

struct Rings {
    static let levels = 4
    static let hole = 0.39
    private(set) var depth = 1
    var width: Double { (1 - Self.hole) / Double(depth) }
    private(set) var sectors = [Sector]()
    private var smallest = 0.0012   // Shares below this are grouped in gray.

    init(tree: DiskTree, focus: Int, measure: Measure, smallest: Double = 0.0012) {
        self.smallest = smallest
        let total = Double(tree.items[focus].usage[measure])
        guard total > 0 else { return }
        append(tree, focus, measure, total, 0, 0, nil, nil)
        depth = (sectors.map(\.level).max() ?? 0) + 1
    }

    private mutating func append(_ tree: DiskTree, _ parent: Int, _ measure: Measure,
                                 _ total: Double, _ level: Int, _ start: Double,
                                 _ rootChild: Int?, _ color: Int?) {
        guard level < Self.levels else { return }
        let last = min(1, start + Double(tree.items[parent].usage[measure]) / total)
        var angle = start
        for (rank, id) in tree.items[parent].order(measure).enumerated() {
            let size = Double(tree.items[id].usage[measure])
            if size == 0 { break }
            let span = size / total
            // The remaining sorted children are all sub-pixel at normal sizes.
            // Show them as a neutral segment. Their rows stay individually available.
            if span < smallest {
                if last > angle {
                    sectors.append(Sector(id: parent, branch: rootChild ?? parent, rank: -1,
                                          level: level, start: angle, end: last, grouped: true))
                }
                return
            }
            let next = min(last, angle + span)
            let branch = rootChild ?? id
            sectors.append(Sector(id: id, branch: branch, rank: color ?? rank, level: level,
                                  start: angle, end: next, grouped: false))
            if tree.items[id].kind == .folder {
                append(tree, id, measure, total, level + 1, angle, branch, color ?? rank)
            }
            angle = next
        }
    }

    func hit(x: Double, y: Double) -> Sector? {
        let radius = hypot(x, y)
        guard radius >= Self.hole, radius < 1 else { return nil }
        let level = Int((radius - Self.hole) / width)
        let raw = atan2(x, -y) / (2 * Double.pi)
        let turn = raw < 0 ? raw + 1 : raw
        return sectors.first { $0.level == level && turn >= $0.start && turn < $0.end }
    }
}
