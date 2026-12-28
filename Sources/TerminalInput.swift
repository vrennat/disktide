import Foundation

// Bytes from the terminal in, keys and mouse events out. Cells count from zero.

enum Key: Equatable {
    case up, down, left, right, pageUp, pageDown, home, end, enter, escape
    case click(column: Int, row: Int)
    case hover(column: Int, row: Int)
    case wheel(Int, column: Int, row: Int)
    case char(Character)
    case graphics   // The terminal said it can draw pictures.
}

// Pointer motion arrives fast enough that reads often end inside a sequence.
// The parser keeps its place between reads: parsed early, its ESC would go back
// a folder and the "m" ending a button release would switch the measure.
// What it holds is bounded, and nothing inside a reply is ever a key, however
// slowly it arrives: time alone cannot tell a late reply from a lost one. A
// stalled one is settled by asking the terminal another question. Answers come
// in order, so when that one arrives, the earlier reply is complete or gone.
// The question is where the cursor is, after moving it to a place that numbers
// the question, so each answer says which one it is. A lone ESC held while an
// answer is owed is dropped, not acted on, if another sequence follows it or
// anything follows it late.
struct KeyParser {
    private enum State {
        case ground, escape
        case underscore            // ESC _, which only a G makes a reply.
        case reply, replyEscape    // Inside a reply, and at its closing ESC \.
        case sequence              // After ESC [ or ESC O.
        case orphan, orphanUnderscore   // An ESC was given up on as a key.
    }
    static let longest = 256
    private var state = State.ground
    private var body = [UInt8]()   // Of a reply or sequence, never past `longest`.
    private var overflowed = false
    private var stalls = 0
    private var stuck = false
    static let patience = 80   // Flushes, about two seconds.
    // While the latest query is unanswered, a lone ESC may be the start of an
    // answer and is not yet taken for the key.
    private(set) var owed = false
    private var queries = 0
    private var late = false   // A held ESC that nothing followed for a while.
    private var unanswered = 0   // Stalls in a row, which space out the asking.
    // 32 places that any terminal has.
    private var place: String { "\(queries / 8 % 4 + 1);\(queries % 8 + 2)" }
    var held: Int { body.count }
    var waiting: Bool { ![.ground, .orphan, .orphanUnderscore].contains(state) }
    // True once for each stall: the caller then asks about the device.
    mutating func takeProbe() -> String? {
        guard stuck else { return nil }
        stuck = false
        unanswered = min(unanswered + 1, 5)
        return ask()
    }
    // The query to send next.
    mutating func ask() -> String {
        queries += 1
        owed = true
        return "\u{1B}[\(place)H\u{1B}[6n"
    }

    mutating func feed(_ bytes: [UInt8]) -> [Key] {
        stalls = 0
        var result = [Key]()
        for byte in bytes { take(byte, into: &result) }
        return result
    }

    private mutating func take(_ byte: UInt8, into result: inout [Key]) {
        switch state {
        case .ground, .orphan:
            if state == .orphan && byte == UInt8(ascii: "_") {
                state = .orphanUnderscore
            } else if byte == 27 {
                state = .escape
            } else {
                state = .ground
                switch byte {
                case 13, 10: result.append(.enter)
                case 127, 8: result.append(.left)
                default: result.append(.char(Character(UnicodeScalar(byte))))
                }
            }
        case .escape:
            let stale = late
            late = false
            if byte == UInt8(ascii: "_") {
                state = .underscore
            } else if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "O") {
                begin(.sequence)
            } else {
                if !(owed && (byte == 27 || stale)) { result.append(.escape) }
                state = .ground
                take(byte, into: &result)
            }
        case .underscore, .orphanUnderscore:
            if byte == UInt8(ascii: "G") {
                begin(.reply)
            } else if byte == 27 {
                state = .escape   // A reply that never got further.
            } else {
                // Alt with an underscore. A given-up ESC has been reported.
                if state == .underscore { result += [.escape, .char("_")] }
                state = .ground
                take(byte, into: &result)
            }
        case .reply:
            if byte == 27 {
                state = .replyEscape
            } else if byte < 32 {   // No reply holds these, so it was lost.
                state = .ground
                take(byte, into: &result)
            } else {
                keep(byte)
            }
        case .replyEscape:
            if byte == UInt8(ascii: "\\") {
                if !overflowed && String(decoding: body, as: UTF8.self) == "i=\(TerminalGraphics.queryID);OK" {
                    result.append(.graphics)
                }
                begin(.ground)
            } else if byte != 27 {   // Any other ESC means the rest was lost.
                state = .escape
                take(byte, into: &result)
            }
        case .sequence:
            if byte == 27 {   // A new ESC means the rest of this one was lost.
                state = .escape
            } else if (0x40...0x7E).contains(byte) {
                keep(byte)
                // Earlier answers are older questions, and settle nothing.
                if owed && String(decoding: body, as: UTF8.self) == "\(place)R" {
                    owed = false
                    unanswered = 0
                }
                if !overflowed, let key = Self.key(String(decoding: body, as: UTF8.self)) { result.append(key) }
                begin(.ground)
            } else {
                keep(byte)
            }
        }
    }

    private mutating func begin(_ next: State) {
        state = next
        body = []
        overflowed = false
    }
    private mutating func keep(_ byte: UInt8) {
        if body.count < Self.longest { body.append(byte) } else { overflowed = true }
    }

    // Nothing followed, so a held ESC was the key itself.
    mutating func flush() -> [Key] {
        if state == .escape && !owed {
            state = .orphan
            return [.escape]
        }
        if state == .escape { late = true }
        guard waiting else { return [] }
        stalls += 1
        if stalls >= Self.patience << unanswered {
            stalls = 0
            stuck = true
        }
        return []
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
