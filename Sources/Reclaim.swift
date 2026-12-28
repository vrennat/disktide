import Foundation

// Folders and files in a scan that are commonly safe to give up, and how. It
// only reports: nothing here removes anything.

struct Candidate: Equatable, Sendable {
    enum Safety: String, Codable, Sendable {
        case rebuildable      // A build makes it again.
        case redownloadable   // A cache that is fetched again.
        case review           // May hold the only copy of something.
    }
    var id: Int
    var path: String
    var category: String
    var safety: Safety
    var command: String?
    var advice: String
}

struct Reclaim {
    let tree: DiskTree
    let measure: Measure
    let minimum: Int64
    let home: String

    private struct Match {
        let category: String
        let safety: Candidate.Safety
        var command: String? = nil   // Nil for removing the path itself, unless `manual`.
        var manual = false           // No command: a person decides.
        let advice: String
    }

    // Largest first. A match is not searched for further matches.
    func candidates() -> [Candidate] {
        var found = [Candidate]()
        var pending = [(0, Self.plain(tree.root.path))]
        while let (id, path) = pending.popLast() {
            let item = tree.items[id]
            if item.usage[measure] < minimum { continue }
            if let match = match(item, path), present(path, folder: item.kind == .folder) {
                found.append(candidate(id, path, match))
                continue
            }
            for child in item.children where tree.items[child].kind == .folder || tree.items[child].kind == .file {
                pending.append((child, path == "/" ? "/" + tree.items[child].name : path + "/" + tree.items[child].name))
            }
        }
        return found.sorted { (tree.items[$0.id].usage[measure], $1.path) > (tree.items[$1.id].usage[measure], $0.path) }
    }

    // The startup data volume holds the same files under a longer name.
    static func plain(_ path: String) -> String {
        path.hasPrefix("/System/Volumes/Data/") ? String(path.dropFirst("/System/Volumes/Data".count)) : path
    }

    private func present(_ path: String, folder: Bool) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFREG)
    }

    private func candidate(_ id: Int, _ path: String, _ match: Match) -> Candidate {
        // A name with a newline or a hidden character must not become a command.
        let safe = TerminalText.clean(path) == path
        let remove = (tree.items[id].kind == .folder ? "rm -rf -- " : "rm -- ") + TerminalText.quoted(path)
        return Candidate(id: id, path: path, category: match.category, safety: match.safety,
                         command: match.manual || !safe ? nil : match.command ?? remove, advice: match.advice)
    }

    private func match(_ item: Item, _ path: String) -> Match? {
        let inHome = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : nil
        if item.kind == .file { return inHome.flatMap { installer(item.name, $0) } }
        guard item.kind == .folder else { return nil }
        if let inHome, let known = known(inHome) { return known }
        return project(item.name, path, inHome)
    }

    // Build output, recognized by the project file beside it. Never inside an
    // app, a library or a hidden folder, where the same names are installed parts.
    private func project(_ name: String, _ path: String, _ inHome: String?) -> Match? {
        let above = (inHome ?? path).split(separator: "/").dropLast()
        if above.contains(where: { $0.hasSuffix(".app") || $0 == "Library" || $0 == "Applications"
            || $0.hasPrefix(".") && $0 != ".worktrees" }) { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        func beside(_ file: String) -> Bool { present(parent + "/" + file, folder: false) }
        switch name {
        case "node_modules" where beside("package.json"):
            return Match(category: "JavaScript dependencies", safety: .rebuildable,
                         advice: "Install again with the project's package manager.")
        case ".next" where beside("package.json"):
            return Match(category: "Next.js build output", safety: .rebuildable, advice: "The next build makes it.")
        case "target" where beside("Cargo.toml"):
            return Match(category: "Cargo build output", safety: .rebuildable,
                         command: "cargo clean --manifest-path " + TerminalText.quoted(parent + "/Cargo.toml"),
                         advice: "The next build compiles from scratch.")
        case ".build" where beside("Package.swift"):
            return Match(category: "Swift build output", safety: .rebuildable,
                         advice: "The next build compiles from scratch.")
        case ".venv", "venv":
            guard present(path + "/pyvenv.cfg", folder: false) else { return nil }
            let listed = beside("pyproject.toml") || beside("requirements.txt")
            return Match(category: "Python environment", safety: listed ? .rebuildable : .review,
                         manual: !listed,
                         advice: listed ? "Create it again from the project file."
                             : "No list of its packages is beside it.")
        default: return nil
        }
    }

    // Places under the home folder with a known meaning.
    private func known(_ path: String) -> Match? {
        func cache(_ category: String, _ command: String? = nil,
                   _ advice: String = "Fetched again when needed.") -> Match {
            Match(category: category, safety: .redownloadable, command: command, advice: advice)
        }
        func review(_ category: String, _ advice: String, _ command: String? = nil) -> Match {
            Match(category: category, safety: .review, command: command, manual: command == nil, advice: advice)
        }
        switch path {
        case "Library/Developer/Xcode/DerivedData":
            return Match(category: "Xcode build output", safety: .rebuildable, advice: "Xcode builds it again.")
        case "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport":
            return cache("Xcode device symbols", nil, "Copied again when the device is next connected.")
        case "Library/Developer/CoreSimulator/Caches": return cache("Simulator caches")
        case "Library/Developer/CoreSimulator/Devices":
            return review("Simulators", "The command removes only ones this Xcode cannot run.",
                          "xcrun simctl delete unavailable")
        case "Library/Developer/Xcode/Archives":
            return review("Xcode archives", "Needed to read crash reports from shipped builds.")
        case "Library/Application Support/MobileSync/Backup":
            return review("iPhone and iPad backups", "Manage them in Finder, under the device.")
        case "Library/Containers/com.docker.docker":
            return review("Docker data", "Removes unused images and containers. Volumes are kept.",
                          "docker system prune -a")
        case ".Trash": return review("Trash", "Empty it in Finder after looking through it.")
        case "Library/Caches/Homebrew": return cache("Homebrew downloads", "brew cleanup --prune=all")
        case "Library/pnpm/store", ".local/share/pnpm/store": return cache("pnpm store", "pnpm store prune")
        case ".npm/_cacache": return cache("npm cache", "npm cache clean --force")
        case ".bun/install/cache": return cache("Bun cache", "bun pm cache rm")
        case ".cargo/registry": return cache("Cargo registry")
        case ".gradle/caches": return cache("Gradle cache")
        case "go/pkg/mod": return cache("Go modules", "go clean -modcache")
        default: break
        }
        let parts = path.split(separator: "/")
        if parts.count == 3, parts[0] == "Library", parts[1] == "Caches", !parts[2].hasPrefix("com.apple.") {
            return cache("App cache", nil, "Quit the app it belongs to first.")
        }
        if parts.count == 2, parts[0] == ".cache" { return cache("Tool cache") }
        return nil
    }

    private func installer(_ name: String, _ path: String) -> Match? {
        guard path.hasPrefix("Downloads/"),
              ["dmg", "pkg", "iso", "xip"].contains((name as NSString).pathExtension.lowercased()) else { return nil }
        return Match(category: "Downloaded installer", safety: .review, manual: true,
                     advice: "Remove it if the app is installed or can be downloaded again.")
    }
}
