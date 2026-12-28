import Foundation

// What the rest of the machine says about a folder: whether something is using
// it, and what the tools that own it report. Everything here only reads.

typealias Runner = @Sendable (_ arguments: [String], _ seconds: Double) -> (status: Int32, output: String)?

enum Tool {
    // Nil if it could not start or did not answer in time.
    static let run: Runner = { arguments, seconds in
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        // Its own folder must not count as one in use, nor a caller's settings redirect git.
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["LC_ALL"] = "en_US.UTF-8"
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        // Git must not fetch, or write to the repository, to answer.
        process.environment?["GIT_NO_LAZY_FETCH"] = "1"
        process.environment?["GIT_OPTIONAL_LOCKS"] = "0"
        final class Box: @unchecked Sendable { var data = Data() }
        let box = Box(), read = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return nil }
        DispatchQueue.global().async {
            box.data = pipe.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        // One limit for both: it may close its output and stay, or leave it open and go.
        let limit = DispatchTime.now() + seconds
        guard read.wait(timeout: limit) == .success, ended.wait(timeout: limit) == .success else {
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        return (process.terminationStatus, String(decoding: box.data, as: UTF8.self))
    }
}

// A snapshot of what running processes have open.
struct Activity: Sendable {
    var open = [String]()      // Files and folders held open.
    var working = [String]()   // Current folders.
    var commands = [String]()

    static func now(_ run: Runner, own: Int32 = getpid()) -> Activity? {
        guard let files = run(["lsof", "-nP", "-w", "-Fpfn"], 30), files.status == 0, !files.output.isEmpty,
              let processes = run(["ps", "-axww", "-o", "pid=,command="], 15), processes.status == 0 else { return nil }
        var activity = Activity(), mine = false, current = false
        for line in files.output.split(separator: "\n") {
            // lsof doubles each backslash.
            let value = String(line.dropFirst()).replacingOccurrences(of: #"\\"#, with: #"\"#)
            switch line.first {
            case "p": mine = value == String(own)
            case "f": current = value == "cwd"
            case "n" where !mine && value.hasPrefix("/"):
                let path = Reclaim.plain(value)
                if current { activity.working.append(path) } else { activity.open.append(path) }
            default: break
            }
        }
        for line in processes.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0] != String(own) { activity.commands.append(String(parts[1])) }
        }
        return activity
    }

    // Why `path` counts as in use. `project` is the folder a build would run in.
    func use(of path: String, project: String?) -> String? {
        let inside = path + "/"
        if (open + working).contains(where: { $0 == path || $0.hasPrefix(inside) }) {
            return "A running process has it open."
        }
        if let project, working.contains(where: { $0 == project || $0.hasPrefix(project + "/") }) {
            return "A process is working in its project."
        }
        if commands.contains(where: { $0.contains(path) }) { return "A running process names it." }
        return nil
    }
}

struct Simulator: Codable, Equatable, Sendable {
    var name: String
    var udid: String
    var bytes: Int64
    var lastUsed: String?
    var available: Bool

    static func list(_ run: Runner) -> [Simulator]? {
        struct Listing: Decodable {
            struct Device: Decodable {
                let name, udid: String
                let dataPathSize: Int64?
                let lastUsedAt, lastBootedAt: String?
                let isAvailable: Bool?
            }
            let devices: [String: [Device]]
        }
        guard let reply = run(["xcrun", "simctl", "list", "devices", "--json"], 20), reply.status == 0,
              let listing = try? JSONDecoder().decode(Listing.self, from: Data(reply.output.utf8)) else { return nil }
        return listing.devices.values.joined().map {
            Simulator(name: $0.name, udid: $0.udid, bytes: $0.dataPathSize ?? 0,
                      lastUsed: $0.lastUsedAt ?? $0.lastBootedAt, available: $0.isAvailable ?? true)
        }
    }
}

enum Worktree {
    // The main checkout of a linked worktree whose commit is already on the main
    // branch. Only asks questions that run nothing the repository configures.
    static func merged(_ path: String, _ run: Runner) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path + "/.git") else { return nil }
        defer { try? handle.close() }
        let link = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.hasPrefix("gitdir: /"), let end = link.range(of: "/.git/worktrees/") else { return nil }
        let main = String(link[link.index(link.startIndex, offsetBy: 8)..<end.lowerBound])
        func git(_ arguments: [String]) -> Int32? {
            run(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", path] + arguments, 10)?
                .status
        }
        // Only the branch work is merged into counts, not any that happens to hold it.
        let branches = ["refs/remotes/origin/HEAD", "refs/remotes/origin/main", "refs/remotes/origin/master",
                        "refs/heads/main", "refs/heads/master"]
        for branch in branches {
            switch git(["rev-parse", "--verify", "-q", branch]) {
            case 0: return git(["merge-base", "--is-ancestor", "HEAD", branch]) == 0 ? main : nil
            case 1: continue          // No such branch.
            default: return nil       // Git could not say, so neither can this.
            }
        }
        return nil
    }
}
