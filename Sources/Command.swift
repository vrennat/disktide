import Foundation

// The `disktide` command: a symbolic link to the app's own executable, which
// starts terminal mode when it is run under that name.
enum Command {
    static let name = "disktide"

    // The folder arguments for terminal mode, or nil to open the window.
    static func terminalArguments(_ arguments: [String]) -> [String]? {
        guard let program = arguments.first else { return nil }
        let rest = Array(arguments.dropFirst())
        if rest.first == "--tui" { return Array(rest.dropFirst()) }
        // A named command is for the terminal however the program was run.
        if let first = rest.first, AgentCommand.names.contains(first) { return rest }
        // Case matters: the executable in the bundle is "DiskTide".
        return program.split(separator: "/").last.map(String.init) == name ? rest : nil
    }

    // Only an installed copy: a build folder or a quarantined copy can vanish.
    static func installed(_ bundle: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let parent = bundle.deletingLastPathComponent().path
        return parent == "/Applications" || parent == home.appendingPathComponent("Applications").path
    }

    // Folders usually on PATH, the likeliest first.
    static var folders: [URL] {
        [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")]
    }

    // Links from the first writable folder. Returns the link, or nil if there
    // is no such folder or something other than our own link has the name.
    @discardableResult
    static func link(to executable: URL, in folders: [URL] = folders) -> URL? {
        let files = FileManager.default
        var directory = ObjCBool(false)
        guard let folder = folders.first(where: {
            files.fileExists(atPath: $0.path, isDirectory: &directory) && directory.boolValue
                && files.isWritableFile(atPath: $0.path)
        }) else { return nil }
        let link = folder.appendingPathComponent(name)
        if let target = try? files.destinationOfSymbolicLink(atPath: link.path) {
            if target == executable.path { return link }
            guard target.hasSuffix(".app/Contents/MacOS/DiskTide"), unlink(link.path) == 0 else { return nil }
        }
        // Fails, changing nothing, if a file already has the name.
        return symlink(executable.path, link.path) == 0 ? link : nil
    }
}
