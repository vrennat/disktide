import Foundation

// Folders and files in a scan that are commonly safe to give up, and how. It
// only reports: nothing here removes anything. A command removes exactly the
// path that was measured, so no tool's settings can point it elsewhere, and
// none is offered for contents that could not be looked through.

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
        // Given the quoted path. Nil for removing it, unless `manual`.
        var command: (@Sendable (String) -> String)? = nil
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

    // Still there, and reached without a link anywhere on the way.
    private func present(_ path: String, folder: Bool) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFREG),
              let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        return Self.plain(String(cString: resolved)) == path
    }

    // Why the contents of a match need a person, if they do.
    private func hazard(_ id: Int) -> String? {
        let top = tree.items[id]
        if top.unfinished || top.issueCount > 0 { return "Not all of it could be read. Look before removing." }
        var pending = [(id, 0, false)]
        while let (at, depth, fetched) = pending.popLast() {
            for child in tree.items[at].children {
                let item = tree.items[child]
                if item.kind == .mount { return "Another volume is mounted inside." }
                if item.kind == .group { return "Too large to look through. Scan it by itself." }
                // SwiftPM keeps its own clones; any other checkout may hold work.
                if item.name == ".git" && !fetched || top.name != "node_modules" && depth == 0 && item.name == "src"
                    && top.name.hasSuffix("venv") {
                    return "Has a source checkout inside. Look before removing."
                }
                let clones = top.name == ".build" && depth == 0 && ["checkouts", "repositories"].contains(item.name)
                pending.append((child, depth + 1, fetched || clones))
            }
        }
        return nil
    }

    private func candidate(_ id: Int, _ path: String, _ match: Match) -> Candidate {
        // A name with a newline or a hidden character must not become a command.
        let safe = TerminalText.clean(path) == path
        let folder = tree.items[id].kind == .folder
        let remove = (folder ? "rm -rf -- " : "rm -- ") + TerminalText.quoted(path)
        if folder, let reason = hazard(id) {
            return Candidate(id: id, path: path, category: match.category, safety: .review, command: nil,
                             advice: reason)
        }
        return Candidate(id: id, path: path, category: match.category, safety: match.safety,
                         command: match.manual || !safe ? nil : match.command?(TerminalText.quoted(path)) ?? remove,
                         advice: match.advice)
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
        // Cargo marks its own output; a folder of that name may be anything.
        case "target" where beside("Cargo.toml") && ["CACHEDIR.TAG", ".rustc_info.json"].contains(where: {
            present(path + "/" + $0, folder: false) }):
            return Match(category: "Cargo build output", safety: .rebuildable,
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
        func cache(_ category: String, _ advice: String = "Fetched again when needed.",
                   _ command: (@Sendable (String) -> String)? = nil) -> Match {
            Match(category: category, safety: .redownloadable, command: command, advice: advice)
        }
        func review(_ category: String, _ advice: String) -> Match {
            Match(category: category, safety: .review, manual: true, advice: advice)
        }
        switch path {
        case "Library/Developer/Xcode/DerivedData":
            return Match(category: "Xcode build output", safety: .rebuildable, advice: "Xcode builds it again.")
        case "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport":
            return cache("Xcode device symbols", "Copied again when the device is next connected.")
        case "Library/Developer/CoreSimulator/Caches": return cache("Simulator caches")
        case "Library/Developer/CoreSimulator/Devices":
            return review("Simulators", "`xcrun simctl delete unavailable` removes only ones this Xcode cannot run.")
        case "Library/Developer/Xcode/Archives":
            return review("Xcode archives", "Needed to read crash reports from shipped builds.")
        case "Library/Application Support/MobileSync/Backup":
            return review("iPhone and iPad backups", "Manage them in Finder, under the device.")
        case "Library/Containers/com.docker.docker":
            return review("Docker data", "`docker system df` shows what Docker itself can prune.")
        case ".Trash": return review("Trash", "Empty it in Finder after looking through it.")
        case "Library/Caches/Homebrew": return cache("Homebrew downloads")
        case "Library/pnpm/store", ".local/share/pnpm/store": return cache("pnpm store")
        case ".npm/_cacache": return cache("npm cache")
        case ".bun/install/cache": return cache("Bun cache")
        case ".cargo/registry": return cache("Cargo registry")
        case ".gradle/caches": return cache("Gradle cache")
        case "go/pkg/mod":   // Its folders are read-only, so Go has to remove them.
            return cache("Go modules", "Fetched again when needed.") { "GOMODCACHE=\($0) go clean -modcache" }
        default: break
        }
        // Apps keep more than caches in these: editors store local history there.
        let parts = path.split(separator: "/")
        if parts.count == 3, parts[0] == "Library", parts[1] == "Caches", !parts[2].hasPrefix("com.apple.") {
            if parts[2] == "JetBrains" || parts[2] == "Google" {
                return review("App cache", "Can hold an editor's only copy of local history.")
            }
            return Match(category: "App cache", safety: .review,
                         advice: "Usually fetched again, but not always. Quit the app first.")
        }
        if parts.count == 2, parts[0] == ".cache" {
            return Match(category: "Tool cache", safety: .review, advice: "Check what the tool keeps there.")
        }
        return nil
    }

    private func installer(_ name: String, _ path: String) -> Match? {
        guard path.hasPrefix("Downloads/"),
              ["dmg", "pkg", "iso", "xip"].contains((name as NSString).pathExtension.lowercased()) else { return nil }
        return Match(category: "Downloaded installer", safety: .review, manual: true,
                     advice: "Remove it if the app is installed or can be downloaded again.")
    }
}
