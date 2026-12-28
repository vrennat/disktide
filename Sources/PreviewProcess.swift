import Foundation
import ImageIO

// Decoding runs in a second copy of this program. A file that hangs or crashes
// a macOS decoder then costs one process, which can be killed.

struct PreviewRequest: Equatable, Sendable {
    let url: URL
    let page: Int
    let pixels: Int
    let peek: Bool   // Not asked for, so some files stay unread.
}

struct PreviewResult: Sendable {
    let content: PreviewContent
    let png: Data?
}

// What the helper writes to its output.
private struct Wire: Codable {
    var meta: String
    var pages: Int
    var note: String?
    var lines: [[Span]]?
    var truncated: Bool?
    var png: Data?

    init(_ content: PreviewContent) {
        meta = content.meta
        pages = content.pages
        switch content.body {
        case .note(let text): note = text
        case .text(let text, let cut): (lines, truncated) = (text, cut)
        case .picture(let picture):
            png = TerminalGraphics.png(picture.image)
            if png == nil { note = "Could not draw this file." }
        }
    }

    var result: PreviewResult? {
        var body: PreviewContent.Body
        if let png {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            body = .picture(PreviewPicture(image: image))
        } else if let lines {
            body = .text(lines, truncated: truncated ?? false)
        } else if let note {
            body = .note(note)
        } else {
            return nil
        }
        return PreviewResult(content: PreviewContent(meta: meta, body: body, pages: pages), png: png)
    }
}

// One preview being loaded by a helper process.
final class PreviewProcess: @unchecked Sendable {
    static let flag = "--preview-helper"
    static let timeLimit = 20.0   // Seconds.

    let request: PreviewRequest
    private let process = Process()
    private let scratch = FileManager.default.temporaryDirectory
        .appendingPathComponent("DiskTide-preview-\(UUID())", isDirectory: true)
    private let lock = NSLock()
    private var result: PreviewResult?
    private var expired = false

    init(_ request: PreviewRequest, executable: URL, limit: Double = timeLimit) {
        self.request = request
        let output = Pipe()
        process.executableURL = executable
        process.arguments = [Self.flag, request.url.path, String(request.page), String(request.pixels),
                             request.peek ? "1" : "0", scratch.path, String(Int(limit) + 5)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            // Holds the thumbnail copy, and is removed here however the helper ends.
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try process.run()
        } catch {
            fail("Could not start the preview.")
            return
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) { [weak self] in self?.expire() }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try? FileManager.default.removeItem(at: scratch)
            if let found = (try? JSONDecoder().decode(Wire.self, from: data))?.result {
                lock.withLock { result = found }
            } else {
                fail(lock.withLock { expired } ? "The preview took too long." : "Could not read this file.")
            }
        }
    }

    var finished: PreviewResult? { lock.withLock { result } }
    var running: Bool { process.isRunning }

    func cancel() {
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(at: scratch)
    }

    private func expire() {
        guard finished == nil, process.isRunning else { return }
        lock.withLock { expired = true }
        kill(process.processIdentifier, SIGKILL)
    }

    private func fail(_ note: String) {
        try? FileManager.default.removeItem(at: scratch)
        lock.withLock {
            result = PreviewResult(content: PreviewContent(meta: "Not shown", body: .note(note)), png: nil)
        }
    }

    // The helper's side. `arguments` follow the flag.
    static func serve(_ arguments: [String]) -> Int32 {
        guard arguments.count == 6, let page = Int(arguments[1]), let pixels = Int(arguments[2]),
              let life = UInt32(arguments[5]) else { return 2 }
        alarm(life)   // Ends a stuck helper even if its parent is gone.
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let content = await FilePreview.load(URL(fileURLWithPath: arguments[0]), page: page, pixels: pixels,
                                                 peek: arguments[3] == "1",
                                                 scratch: URL(fileURLWithPath: arguments[4], isDirectory: true))
            if let data = try? JSONEncoder().encode(Wire(content)) {
                try? FileHandle.standardOutput.write(contentsOf: data)
            }
            done.signal()
        }
        done.wait()
        return 0
    }
}
