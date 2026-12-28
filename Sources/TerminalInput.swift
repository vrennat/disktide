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
// What it holds is bounded, and nothing that reads as the graphics reply is ever
// a key, however slowly it arrives. A byte the reply cannot hold ends it, so a
// reply cut short does not swallow what is typed after it.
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
    // Until the terminal has answered, a lone ESC may be the start of its reply
    // and is not yet taken for the key.
    var negotiating = false
    var held: Int { body.count }
    var waiting: Bool { [.escape, .underscore, .sequence].contains(state) }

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
            if byte == UInt8(ascii: "_") {
                state = .underscore
            } else if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "O") {
                begin(.sequence)
            } else {
                result.append(.escape)
                state = .ground
                take(byte, into: &result)
            }
        case .underscore, .orphanUnderscore:
            if byte == UInt8(ascii: "G") {
                begin(.reply)
            } else {
                // Alt with an underscore. A given-up ESC has been reported.
                if state == .underscore { result += [.escape, .char("_")] }
                state = .ground
                take(byte, into: &result)
            }
        case .reply:
            if byte == 27 {
                state = .replyEscape
            } else if !continuesReply(byte) {   // So the rest was lost.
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
            } else {   // Any other ESC means the rest of the reply was lost.
                state = .escape
                take(byte, into: &result)
            }
        case .sequence:
            if byte == 27 {   // A new ESC means the rest of this one was lost.
                state = .escape
            } else if (0x40...0x7E).contains(byte) {
                keep(byte)
                // The answer about the device, asked for after the graphics one.
                if byte == UInt8(ascii: "c") && body.first == UInt8(ascii: "?") { negotiating = false }
                if !overflowed, let key = Self.key(String(decoding: body, as: UTF8.self)) { result.append(key) }
                begin(.ground)
            } else {
                keep(byte)
            }
        }
    }

    // The reply to the query is OK, or a code in capitals, a colon and any text.
    private func continuesReply(_ byte: UInt8) -> Bool {
        guard byte >= 32, byte != 127 else { return false }
        if overflowed { return true }
        let text = String(decoding: body + [byte], as: UTF8.self)
        let start = "i=\(TerminalGraphics.queryID);"
        if (start + "OK").hasPrefix(text) { return true }
        guard text.hasPrefix(start + "E") else { return false }
        let code = text.dropFirst(start.count)
        return code.contains(":") || code.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "_" }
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
        switch state {
        case .escape where !negotiating:
            state = .orphan
            return [.escape]
        case .underscore, .sequence:
            stalls += 1
            if stalls >= 80 {   // About two seconds.
                if state == .underscore { state = .orphanUnderscore } else { begin(.ground) }
            }
            return []
        default:
            return []
        }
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
