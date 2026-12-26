import Foundation

// Fixed pages avoid doubling and copying the entire result as the tree grows.
struct ItemStore: RandomAccessCollection, Sendable {
    private static let shift = 11
    private static let length = 1 << shift
    private var pages = [[Item]]()
    let startIndex = 0
    private(set) var endIndex = 0
    subscript(_ index: Int) -> Item {
        get { pages[index >> Self.shift][index & (Self.length - 1)] }
        _modify { yield &pages[index >> Self.shift][index & (Self.length - 1)] }
    }
    mutating func append(_ item: Item) {
        if endIndex & (Self.length - 1) == 0 {
            var page = [Item]()
            page.reserveCapacity(Self.length)
            pages.append(page)
        }
        pages[endIndex >> Self.shift].append(item)
        endIndex += 1
    }
}

struct ScanBudget {
    // Charge names, per-row storage, ordering indices and allocation overhead.
    // Reserve the last part for shallow folders regardless of traversal order.
    var detailBytes = 288 * 1024 * 1024
    var shallowBytes = 16 * 1024 * 1024
    var indexBytes = 272 * 1024 * 1024
    var maxDepth = 512

    mutating func keep(name: String, depth: Int, folder: Bool) -> Bool {
        let charge = MemoryLayout<Item>.stride + 64 + name.utf8.count
        if detailBytes >= charge {
            detailBytes -= charge
            return true
        }
        if (depth <= 2 || (depth <= 5 && folder)) && shallowBytes >= charge {
            shallowBytes -= charge
            return true
        }
        return false
    }
}

// Separate namespaces for folders and regular files. The device is validated
// before looking up an inode. Sharding spreads dictionary growth out instead
// of allocating another whole-volume table during each resize.
struct IdentityIndex {
    private var buckets = Array(repeating: [UInt64: UInt32](), count: 512)
    private(set) var cost = 0
    private func shard(_ inode: UInt64, folder: Bool) -> Int {
        Int((inode &* 11400714819323198485) >> 56) + (folder ? 256 : 0)
    }
    func lookup(_ inode: UInt64, folder: Bool) -> Int? {
        buckets[shard(inode, folder: folder)][inode].map(Int.init)
    }
    mutating func remember(_ inode: UInt64, folder: Bool, id: Int) {
        let i = shard(inode, folder: folder)
        let old = buckets[i].capacity
        buckets[i][inode] = UInt32(id)
        // 8-byte keys + 4-byte values at 75% occupancy, plus control space.
        cost += (buckets[i].capacity - old) * 18
    }
}
