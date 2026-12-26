import Foundation

// Bytes from the terminal in, keys and mouse events out. Cells count from zero.

enum Key: Equatable {
    case up, down, left, right, pageUp, pageDown, home, end, enter, escape
    case click(column: Int, row: Int)
    case hover(column: Int, row: Int)
    case wheel(Int, column: Int, row: Int)
    case char(Character)
}

// Pointer motion arrives fast enough that reads often end inside a sequence.
// The unfinished part is held for the next read: parsed early, its ESC would go
// back a folder and the "m" ending a button release would switch the measure.
struct KeyParser {
    private var held = [UInt8]()
    var waiting: Bool { !held.isEmpty }

    mutating func feed(_ bytes: [UInt8]) -> [Key] {
        let input = held + bytes
        held = []
        var result = [Key]()
        var i = 0
        while i < input.count {
            let start = i
            let byte = input[i]
            i += 1
            guard byte == 27 else {
                switch byte {
                case 13, 10: result.append(.enter)
                case 127, 8: result.append(.left)
                default: result.append(.char(Character(UnicodeScalar(byte))))
                }
                continue
            }
            guard i < input.count else {
                held = [27]
                break
            }
            guard input[i] == UInt8(ascii: "[") || input[i] == UInt8(ascii: "O") else {
                result.append(.escape)
                continue
            }
            i += 1
            // A new ESC means the rest of this sequence was lost.
            while i < input.count, input[i] != 27, !(0x40...0x7E).contains(input[i]) { i += 1 }
            guard i < input.count else {
                held = Array(input[start...])
                break
            }
            if input[i] == 27 { continue }
            i += 1
            if let key = Self.key(String(decoding: input[(start + 2)..<i], as: UTF8.self)) { result.append(key) }
        }
        return result
    }

    // Nothing followed, so a held ESC was the key itself.
    mutating func flush() -> [Key] {
        defer { held = [] }
        return held == [27] ? [.escape] : []
    }

    private static func key(_ body: String) -> Key? {
        switch body {
        case "A": return .up
        case "B": return .down
        case "C": return .right
        case "D": return .left
        case "H", "1~": return .home
        case "F", "4~": return .end
        case "5~": return .pageUp
        case "6~": return .pageDown
        default:
            // SGR mouse: <button;column;row followed by M (press or motion).
            guard body.hasPrefix("<"), body.hasSuffix("M") else { return nil }
            let parts = body.dropFirst().dropLast().split(separator: ";").compactMap { UInt16($0) }
            guard parts.count == 3 else { return nil }
            let column = Int(parts[1]) - 1, row = Int(parts[2]) - 1
            switch parts[0] {
            case 0: return .click(column: column, row: row)
            case 32..<64: return .hover(column: column, row: row)   // With or without a button held.
            case 64: return .wheel(-3, column: column, row: row)
            case 65: return .wheel(3, column: column, row: row)
            default: return nil
            }
        }
    }
}
