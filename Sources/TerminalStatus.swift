import Foundation

// What the terminal is told about this program besides its screen: a status
// (OSC 7501, https://www.superlogical.com/rex/docs/build/program-status) and a
// title. Terminals that know neither ignore them.
enum ProgramStatus: Equatable {
    case idle, clear
    case working(String), blocked(String), done(String), error(String)

    var sequence: String {
        switch self {
        case .clear: Self.report("clear")
        case .idle: Self.report("idle")
        case .working(let message): Self.report("working", message)
        case .blocked(let message): Self.report("blocked", message)
        case .done(let message): Self.report("done", message)
        case .error(let message): Self.report("error", message)
        }
    }

    // Each report replaces the last one whole, so every one names the app.
    private static func report(_ state: String, _ message: String? = nil) -> String {
        // The protocol refuses control characters and text over 2048 bytes.
        let text = message.map { String(decoding: TerminalText.clean($0).utf8.prefix(2000), as: UTF8.self) }
        let field = text.map { ":msg=" + Data($0.utf8).base64EncodedString() } ?? ""
        return "\u{1B}]7501;state=\(state):app=disktide\(field)\u{1B}\\"
    }
}

enum TerminalTitle {
    // Keep the shell's title on the terminal's stack while running.
    static let save = "\u{1B}[22;2t"
    static let restore = "\u{1B}[23;2t"

    static func sequence(_ folder: String, home: String = NSHomeDirectory()) -> String {
        let short = folder == home ? "~" : folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder
        return "\u{1B}]2;DiskTide \(TerminalText.clean(short))\u{1B}\\"
    }
}
