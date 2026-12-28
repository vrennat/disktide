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
    var modified: Date?          // The newest change anywhere inside.
    var inUse: Bool?             // Nil if that could not be checked.
    var sharedBlocks = false     // Its size is mostly shared with other files.
    var devices: [Simulator]?
    var usage = Usage()          // As it was when looked through, which the command acts on.
    var mark: FileMark?          // Which folder or file that was.
    var folder = true
    var unread = false

    var project: String?         // The folder a build of it runs in.
    var worktree = false
    var whole = Usage()          // Every file in it, however its links are counted.

    mutating func withhold(_ reason: String) { (safety, command, advice) = (.review, nil, reason) }

    // Looking at everything takes a while, so a row is looked through again just
    // before it is offered. What changed or came into use meanwhile gets no command.
    mutating func confirm(_ activity: Activity?) {
        guard command != nil else { return }
        var ignored = Set<[UInt64]>()
        let after = Reclaim.inspect(path, project: project, worktree: worktree, &ignored)
        if after.unread { unread = true }
        let use = activity.flatMap { $0.use(of: path, project: worktree ? path : project) }
        inUse = activity.map { _ in use != nil }
        // Size too: a copy can keep the old dates.
        if after.hazard != nil || after.modified != modified || after.whole != whole || mark == nil
            || mark != FileMark(URL(fileURLWithPath: path)) {
            withhold(after.hazard ?? "It changed while being checked. Run again.")
        } else if activity == nil {
            withhold("Could not tell whether it is in use.")
        } else if let use {
            withhold(use)
        }
    }
}

// Places outside the home folder that fill up.
struct Elsewhere: Sendable {
    var temporary = [String]()   // Folders whose old entries are leftovers.
    var clones: String?          // Where macOS keeps copies of running apps.

    static var system: Elsewhere {
        func resolved(_ path: String) -> String? {
            guard let real = realpath(path, nil) else { return nil }
            defer { free(real) }
            return Reclaim.plain(String(cString: real))
        }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let own = length > 0 ? resolved(String(decoding: buffer.prefix(length - 1).map(UInt8.init), as: UTF8.self)) : nil
        return Elsewhere(temporary: [own, resolved("/private/tmp")].compactMap { $0 },
                         clones: own.flatMap { resolved(($0 as NSString).deletingLastPathComponent + "/X") })
    }
}

struct Reclaim {
    let tree: DiskTree
    let measure: Measure
    let minimum: Int64
    let home: String
    var elsewhere = Elsewhere()
    var activity: Activity?
    var run: Runner = Tool.run
    var now = Date()

    static let recent = 3600.0        // Changed this lately, it may still be in use.
    static let stale = 3 * 86400.0    // Untouched this long, a temporary file is left over.

    private struct Match {
        let category: String
        let safety: Candidate.Safety
        // Given the quoted path. Nil for removing it, unless `manual`.
        var command: (@Sendable (String) -> String)? = nil
        var manual = false           // No command: a person decides.
        let advice: String
        var project: String? = nil   // The folder a build of it runs in.
        var worktree = false
        var shared = false
    }

    // Largest first. A match is not searched for further matches.
    // `seen` holds the hard links counted so far, across every scan of one report.
    func candidates(_ seen: inout Set<[UInt64]>) -> [Candidate] {
        var found = [Candidate]()
        var pending = [(0, Self.plain(tree.root.path))]
        while let (id, path) = pending.popLast() {
            let item = tree.items[id]
            if item.usage[measure] < minimum { continue }
            if let match = match(item, path), Self.present(path, folder: item.kind == .folder) {
                var counted = seen
                let candidate = candidate(id, path, match, &counted)
                // A worktree still being worked in is looked through for its build output.
                if !match.worktree || candidate.command != nil {
                    seen = counted
                    // Much of it may have been counted under another row already.
                    // What could not be read is reported, however little of it was counted.
                    if candidate.usage[measure] >= minimum || candidate.unread { found.append(candidate) }
                    continue
                }
            }
            for child in item.children where tree.items[child].kind == .folder || tree.items[child].kind == .file {
                pending.append((child, path == "/" ? "/" + tree.items[child].name : path + "/" + tree.items[child].name))
            }
        }
        return found.sorted { ($0.usage[measure], $1.path) > ($1.usage[measure], $0.path) }
    }

    // The startup data volume holds the same files under a longer name.
    static func plain(_ path: String) -> String {
        path.hasPrefix("/System/Volumes/Data/") ? String(path.dropFirst("/System/Volumes/Data".count)) : path
    }

    // Still there, and reached without a link anywhere on the way.
    private static func present(_ path: String, folder: Bool) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == (folder ? S_IFDIR : S_IFREG),
              let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        return Self.plain(String(cString: resolved)) == path
    }

    // What is there now, read after the scan: the newest change, and why the
    // contents need a person, if they do.
    static func inspect(_ path: String, project: String?, worktree: Bool,
                        _ seen: inout Set<[UInt64]>) -> (modified: Date?, hazard: String?, usage: Usage, unread: Bool, whole: Usage) {
        let unreadable = "Not all of it could be read. Look before removing."
        var usage = Usage(), whole = Usage()
        var latest = 0, device: dev_t?, hazard: String?, unread = false
        let name = (path as NSString).lastPathComponent
        let projectless = project == nil && !worktree
        let venv = name.hasSuffix("venv"), output = name == "target" || name == ".build"
        // fts, because this visits every file of every match.
        guard let start = strdup(path) else { return (nil, unreadable, usage, true, whole) }
        defer { free(start) }
        var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let walk = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else {
            return (nil, unreadable, usage, true, whole)
        }
        defer { fts_close(walk) }
        errno = 0
        while let entry = fts_read(walk) {
            let kind = Int32(entry.pointee.fts_info)
            if kind == FTS_DP { continue }
            guard kind != FTS_DNR, kind != FTS_ERR, kind != FTS_NS, let info = entry.pointee.fts_statp else {
                (hazard, unread) = (unreadable, true)
                continue
            }
            // Reading a cloud-only folder would download it.
            if kind == FTS_D && info.pointee.st_flags & UInt32(SF_DATALESS) != 0 {
                fts_set(walk, entry, FTS_SKIP)
                (hazard, unread) = (unreadable, true)
            }
            latest = max(latest, info.pointee.st_mtimespec.tv_sec)
            if info.pointee.st_dev != device ?? info.pointee.st_dev { hazard = "Another volume is mounted inside." }
            device = device ?? info.pointee.st_dev
            let size = Usage(allocated: info.pointee.st_blocks * 512,
                             logical: kind == FTS_F ? info.pointee.st_size : 0)
            _ = whole.add(size)
            if info.pointee.st_nlink < 2 || kind == FTS_D
                || seen.insert([UInt64(truncatingIfNeeded: info.pointee.st_dev), info.pointee.st_ino]).inserted {
                _ = usage.add(size)
            }
            let level = entry.pointee.fts_level
            guard level > 0 else { continue }
            // The name is stored at the end of the full path.
            let child = String(cString: entry.pointee.fts_path
                + Int(entry.pointee.fts_pathlen) - Int(entry.pointee.fts_namelen))
            // A linked worktree's own .git is the file that links it.
            if child == ".git" && !(worktree && level == 1) {
                hazard = "Has a source checkout inside. Look before removing."
            }
            // Nothing a build writes puts these at the top of its output.
            if level == 1 && (venv && child == "src"
                || output && (child == "Cargo.toml" || child == "Package.swift" || child == "src")) {
                hazard = "Has source inside. Look before removing."
            }
            // A new environment would not have anything else at its top.
            if venv && level == 1 && !["bin", "lib", "lib64", "include", "share", "etc", "man", "pyvenv.cfg",
                                       ".gitignore", "CACHEDIR.TAG", ".lock", ".DS_Store"].contains(child) {
                hazard = "Holds files a new environment would not have. Look before removing."
            }
            // A bare repository has no .git folder to give it away.
            if child == "HEAD" {
                let folder = String(cString: entry.pointee.fts_path).dropLast(child.utf8.count)
                if ["objects", "refs"].allSatisfy({ present(Self.plain(folder + $0), folder: true) }) {
                    hazard = "Has a Git repository inside. Look before removing."
                }
            }
            if projectless && (child == "Cookies" || child == "Login Data" || child == "Local State"
                || child == "cookies.sqlite" || child == "logins.json") {
                hazard = "Holds a browser profile, which can include sign-ins. Look before removing."
            }
        }
        if errno != 0 { (hazard, unread) = (unreadable, true) }
        return (latest == 0 ? nil : Date(timeIntervalSince1970: Double(latest)), hazard, usage, unread, whole)
    }

    // Only the age, to tell whether something is a leftover.
    private func newest(_ path: String) -> Date? {
        var ignored = Set<[UInt64]>()
        return Self.inspect(path, project: nil, worktree: false, &ignored).modified
    }

    private func candidate(_ id: Int, _ path: String, _ match: Match, _ seen: inout Set<[UInt64]>) -> Candidate {
        // A name with a newline or a hidden character must not become a command.
        let safe = TerminalText.clean(path) == path
        let folder = tree.items[id].kind == .folder
        let remove = (folder ? "rm -rf -- " : "rm -- ") + TerminalText.quoted(path)
        let mark = FileMark(URL(fileURLWithPath: path))   // Before looking through it.
        let (modified, hazard, usage, unseen, whole) = Self.inspect(path, project: match.project, worktree: match.worktree, &seen)
        let item = tree.items[id]
        let use = activity?.use(of: path, project: match.worktree ? path : match.project)
        var result = Candidate(id: id, path: path, category: match.category, safety: match.safety,
                               command: match.manual || !safe ? nil
                                   : match.command?(TerminalText.quoted(path)) ?? remove,
                               advice: match.advice, modified: modified, inUse: activity.map { _ in use != nil },
                               sharedBlocks: match.shared, usage: usage, mark: mark, folder: folder,
                               unread: unseen, project: match.project, worktree: match.worktree, whole: whole)
        let unread = folder && (item.unfinished || item.issueCount > 0)
            ? "Not all of it could be read. Look before removing." : nil
        let blocked = unread ?? hazard ?? use
            ?? (activity == nil ? "Could not tell whether it is in use." : nil)
            ?? (modified.map { now.timeIntervalSince($0) < Self.recent } ?? true
                ? "Changed in the last hour, so it may be in use." : nil)
        if let command = result.command, TerminalText.clean(command) != command { result.command = nil }
        if let blocked {
            // A row that never had a command keeps saying what it is.
            (result.safety, result.command) = (.review, nil)
            result.advice = match.manual ? match.advice + " " + blocked : blocked
        }
        if match.category == "Simulators", let devices = Simulator.list(run) {
            // Only the devices kept in this folder.
            let devices = devices.filter { Self.present(path + "/" + $0.udid, folder: true) }
            result.devices = devices.sorted { ($0.bytes, $1.udid) > ($1.bytes, $0.udid) }
            let gone = devices.filter { !$0.available }
            let effect = gone.isEmpty ? "nothing: no device is unavailable"
                : "about \(ByteText.short(gone.reduce(0) { $0 + $1.bytes })) (\(gone.count) unavailable)"
            // No estimate to act on where it is in use or not all of it was seen.
            if use == nil && activity != nil && unread == nil && hazard == nil { result.advice = "`xcrun simctl delete unavailable` would free \(effect). "
                + "`xcrun simctl delete <udid>` removes one device and its data."
                + (blocked.map { " " + $0 } ?? "") }
        }
        return result
    }

    private func match(_ item: Item, _ path: String) -> Match? {
        let inHome = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : nil
        if item.kind == .file { return inHome.flatMap { installer(item.name, $0) } ?? leftover(path) }
        guard item.kind == .folder else { return nil }
        if let inHome, let known = known(inHome) { return known }
        if let clones = elsewhere.clones, path.hasPrefix(clones + "/"), item.name.hasSuffix(".code_sign_clone") {
            return Match(category: "App code-signing clones", safety: .review, manual: true,
                         advice: "APFS clones of the app, so removing them frees far less than shown. "
                             + "Quitting the app or restarting clears them.", shared: true)
        }
        if let worktree = worktree(item, path) { return worktree }
        return project(item.name, path, inHome) ?? leftover(path)
    }

    private func worktree(_ item: Item, _ path: String) -> Match? {
        guard item.children.contains(where: { tree.items[$0].name == ".git" && tree.items[$0].kind == .file }),
              let main = Worktree.merged(path, run) else { return nil }
        return Match(category: "Merged Git worktree", safety: .review,
                     command: { "git -C \(TerminalText.quoted(main)) worktree remove -- \($0)" },
                     advice: "Its commit is on the main branch. Git refuses if there are uncommitted changes; "
                         + "ignored files such as .env go with it.", worktree: true)
    }

    // An entry of a temporary folder that nobody has touched for days.
    private func leftover(_ path: String) -> Match? {
        guard elsewhere.temporary.contains((path as NSString).deletingLastPathComponent),
              !(path as NSString).lastPathComponent.hasPrefix("com.apple.") else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == getuid(),
              let modified = newest(path),
              now.timeIntervalSince(modified) >= Self.stale else { return nil }
        return Match(category: "Old temporary files", safety: .review,
                     advice: "Untouched for over three days. Check that nothing here was meant to be kept.")
    }

    // Build output, recognized by the project file beside it. Never inside an
    // app, a library or a hidden folder, where the same names are installed parts.
    private func project(_ name: String, _ path: String, _ inHome: String?) -> Match? {
        let above = (inHome ?? path).split(separator: "/").dropLast()
        if above.contains(where: { $0.hasSuffix(".app") || $0 == "Library" || $0 == "Applications"
            || $0.hasPrefix(".") && $0 != ".worktrees" }) { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        func beside(_ file: String) -> Bool { Self.present(parent + "/" + file, folder: false) }
        switch name {
        case "node_modules" where beside("package.json"):
            return Match(category: "JavaScript dependencies", safety: .rebuildable,
                         advice: "Install again with the project's package manager.", project: parent)
        case ".next" where beside("package.json"):
            return Match(category: "Next.js build output", safety: .rebuildable, advice: "The next build makes it.", project: parent)
        // Cargo marks its own output; a folder of that name may be anything.
        case "target" where beside("Cargo.toml") && ["CACHEDIR.TAG", ".rustc_info.json"].contains(where: {
            Self.present(path + "/" + $0, folder: false) }):
            return Match(category: "Cargo build output", safety: .rebuildable,
                         advice: "The next build compiles from scratch.", project: parent)
        case ".build" where beside("Package.swift"):
            return Match(category: "Swift build output", safety: .rebuildable,
                         advice: "The next build compiles from scratch.", project: parent)
        case ".venv", "venv":
            guard Self.present(path + "/pyvenv.cfg", folder: false) else { return nil }
            let listed = beside("pyproject.toml") || beside("requirements.txt")
            return Match(category: "Python environment", safety: listed ? .rebuildable : .review,
                         manual: !listed,
                         advice: listed ? "Create it again from the project file."
                             : "No list of its packages is beside it.", project: parent)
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
        case ".colima/_lima":
            return review("Colima virtual machines", "Images and volumes live inside. `docker system df` shows what "
                          + "can be pruned; the disk here shrinks only after a trim.")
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
