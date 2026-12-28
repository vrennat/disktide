import AVFoundation
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

// Reads one file for the terminal preview. This is the only part of DiskTide
// that opens file data, and only for a file the user asked to see.

struct PreviewPicture: Sendable {
    let image: CGImage
}

struct PreviewContent: Sendable {
    enum Body: Sendable {
        case note(String)
        case text([[Span]], truncated: Bool)
        case picture(PreviewPicture)
    }
    var meta: String
    var body: Body
    var pages = 1
}

// An open regular file, reached without following a link anywhere on the way.
// Decoders read from this descriptor, so a path swapped later changes nothing.
private final class OpenFile {
    let descriptor: Int32
    let info: stat

    init?(_ url: URL) {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var found = stat()
        guard fstat(fd, &found) == 0, found.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            return nil
        }
        descriptor = fd
        info = found
    }
    deinit { close(descriptor) }

    var online: Bool { info.st_flags & UInt32(SF_DATALESS) == 0 }

    func read(limit: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < limit {
            let n = pread(descriptor, &buffer, min(buffer.count, limit - data.count), off_t(data.count))
            if n < 0 { return errno == EINTR ? data : nil }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return data
    }

    // For the decoders that take their bytes through Core Graphics.
    var provider: CGDataProvider? {
        var callbacks = CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                let file = Unmanaged<OpenFile>.fromOpaque(info!).takeUnretainedValue()
                return max(0, pread(file.descriptor, buffer, count, position))
            },
            releaseInfo: { Unmanaged<OpenFile>.fromOpaque($0!).release() })
        return CGDataProvider(directInfo: Unmanaged.passRetained(self).toOpaque(), size: info.st_size,
                              callbacks: &callbacks)
    }
}

enum FilePreview {
    static let textLimit = 512 * 1024
    static let lineLimit = 5000
    static let columnLimit = 1000
    static let pictureLimit = 2560   // Longest side, in pixels.

    // `pixels` is the space the picture will be shown in. A `peek` was not asked
    // for, so it also leaves alone what `held` names.
    static func load(_ url: URL, page: Int, pixels: Int, peek: Bool = false) async -> PreviewContent {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return PreviewContent(meta: "Unavailable", body: .note(String(cString: strerror(errno))))
        }
        var type = UTType(filenameExtension: url.pathExtension)
        var kind = type?.localizedDescription ?? (url.pathExtension.isEmpty ? "File" : url.pathExtension.uppercased())
        let size = ByteText.short(Int64(info.st_size))
        var base = "\(kind) · \(size)"
        guard info.st_mode & S_IFMT == S_IFREG else {
            return PreviewContent(meta: base, body: .note("Not a regular file."))
        }
        // Reading an online-only file would download it.
        let onlineOnly = PreviewContent(meta: base,
                                        body: .note("This file is online only. Previewing it would download it."))
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return onlineOnly }
        guard let file = OpenFile(url) else {
            return PreviewContent(meta: base, body: .note("Could not read this file."))
        }
        guard file.online else { return onlineOnly }
        if peek, let reason = held(file) { return PreviewContent(meta: base, body: .note(reason)) }
        // Passed over already: nothing more is worth decoding.
        let dropped = PreviewContent(meta: base, body: .note("Not loaded."))
        guard !Task.isCancelled, let head = file.read(limit: textLimit) else {
            return Task.isCancelled ? dropped : PreviewContent(meta: base, body: .note("Could not read this file."))
        }
        // macOS takes these for MPEG transport streams. Source has no zero bytes.
        if ["ts", "mts"].contains(url.pathExtension.lowercased()), !head.prefix(4096).contains(0) {
            type = .sourceCode
            kind = UTType.sourceCode.localizedDescription ?? kind
            base = "\(kind) · \(size)"
        }
        let side = max(64, min(pictureLimit, pixels))
        if type?.conforms(to: .pdf) == true { return pdf(file, page: page, side: side, size: size) }
        // SVG is an image type that ImageIO cannot draw, and reads well as text.
        if type?.conforms(to: .image) == true, let shown = image(file, side: side, base: base) { return shown }
        if let type, type.conforms(to: .audiovisualContent),
           let shown = await video(file, type: type, side: side, base: base) {
            return shown
        }
        if !head.contains(0) { return text(head, url: url, total: Int64(file.info.st_size), base: base) }
        if Task.isCancelled { return dropped }
        if let picture = await thumbnail(file, named: url.pathExtension, side: side) {
            return PreviewContent(meta: base, body: .picture(picture))
        }
        return PreviewContent(meta: base, body: .text(hex(head.prefix(512)), truncated: head.count > 512))
    }

    private static func text(_ data: Data, url: URL, total: Int64, base: String) -> PreviewContent {
        var lines = String(decoding: data, as: UTF8.self).unicodeScalars
            .split(separator: "\n", maxSplits: lineLimit, omittingEmptySubsequences: false)
        var truncated = total > Int64(data.count) || lines.count > lineLimit
        if lines.count > lineLimit { lines.removeLast() }
        if lines.last?.isEmpty == true { lines.removeLast() }
        let cleaned = lines.map { line -> String in
            var result = String.UnicodeScalarView()
            var column = 0
            for scalar in line where scalar != "\r" && scalar != "\u{FEFF}" {
                if column >= columnLimit { truncated = true; break }
                if scalar == "\t" {
                    let spaces = 4 - column % 4
                    result.append(contentsOf: String(repeating: " ", count: spaces).unicodeScalars)
                    column += spaces
                } else {
                    result.append(scalar)
                    column += 1
                }
            }
            // Escape codes in a file must never reach the terminal.
            return TerminalText.clean(String(result))
        }
        let count = "\(cleaned.count.formatted())\(truncated ? "+" : "") " + (cleaned.count == 1 ? "line" : "lines")
        let syntax = Syntax(extension: url.pathExtension, name: url.lastPathComponent)
        return PreviewContent(meta: "\(base) · \(count)", body: .text(syntax.highlight(cleaned), truncated: truncated))
    }

    private static func hex(_ data: Data) -> [[Span]] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 16).map { start in
            let row = bytes[start..<min(start + 16, bytes.count)]
            let digits = row.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(row.map { (32..<127).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return [Span(text: String(format: "%06x  ", start), ink: .comment),
                    Span(text: digits.padding(toLength: 49, withPad: " ", startingAt: 0), ink: .plain),
                    Span(text: ascii, ink: .string)]
        }
    }

    private static func image(_ file: OpenFile, side: Int, base: String) -> PreviewContent? {
        guard let provider = file.provider,
              let source = CGImageSourceCreateWithDataProvider(provider, nil) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        guard let shown = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var meta = base
        if var width = properties?[kCGImagePropertyPixelWidth] as? Int,
           var height = properties?[kCGImagePropertyPixelHeight] as? Int {
            // Orientations 5 to 8 turn the picture a quarter turn.
            if (properties?[kCGImagePropertyOrientation] as? Int ?? 1) > 4 { swap(&width, &height) }
            meta += " · \(width) × \(height)"
        }
        return PreviewContent(meta: meta, body: .picture(PreviewPicture(image: shown)))
    }

    private static func pdf(_ file: OpenFile, page: Int, side: Int, size: String) -> PreviewContent {
        let base = "PDF · \(size)"
        guard let provider = file.provider, let document = CGPDFDocument(provider) else {
            return PreviewContent(meta: base, body: .note("Could not read this PDF."))
        }
        guard document.isUnlocked || document.unlockWithPassword("") else {
            return PreviewContent(meta: base, body: .note("This PDF needs a password."))
        }
        let count = document.numberOfPages
        let number = max(1, min(count, page + 1))
        guard let sheet = document.page(at: number) else {
            return PreviewContent(meta: base, body: .note("This PDF has no pages."))
        }
        let box = sheet.getBoxRect(.cropBox)
        let turned = abs(sheet.rotationAngle) % 180 == 90
        let width = turned ? box.height : box.width, height = turned ? box.width : box.height
        guard width > 0, height > 0 else { return PreviewContent(meta: base, body: .note("This page is empty.")) }
        let scale = CGFloat(side) / max(width, height)
        let target = CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
        guard let context = bitmap(width: Int(target.width), height: Int(target.height)) else {
            return PreviewContent(meta: base, body: .note("Could not draw this page."))
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: target))
        // getDrawingTransform only shrinks, so scale up separately.
        if Task.isCancelled { return PreviewContent(meta: base, body: .note("Not loaded.")) }
        context.scaleBy(x: scale, y: scale)
        context.concatenate(sheet.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height),
                                                      rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(sheet)
        guard let image = context.makeImage() else {
            return PreviewContent(meta: base, body: .note("Could not draw this page."))
        }
        return PreviewContent(meta: "\(base) · page \(number) of \(count)",
                              body: .picture(PreviewPicture(image: image)), pages: count)
    }

    private static func video(_ file: OpenFile, type: UTType, side: Int, base: String) async -> PreviewContent? {
        // A movie can name other files and addresses. Follow none of them.
        var options: [String: Any] = [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue]
        // The descriptor's name has no extension to tell the format by.
        options[AVURLAssetOverrideMIMETypeKey] = type.preferredMIMEType
        let asset = AVURLAsset(url: URL(fileURLWithPath: "/dev/fd/\(file.descriptor)"), options: options)
        defer { withExtendedLifetime(file) {} }
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = duration.seconds.isFinite ? max(0, Int(duration.seconds.rounded())) : 0
        let time = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        var meta = "\(base) · \(time)"
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else {
            return PreviewContent(meta: meta, body: .note("Audio. Press O to play it."))
        }
        if let size = try? await track.load(.naturalSize), let turn = try? await track.load(.preferredTransform) {
            let shown = size.applying(turn)
            meta += " · \(Int(abs(shown.width))) × \(Int(abs(shown.height)))"
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side, height: side)
        if Task.isCancelled { return PreviewContent(meta: meta, body: .note("Not loaded.")) }
        // A tenth of the way in skips black lead-ins.
        let at = CMTime(seconds: min(duration.seconds.isFinite ? duration.seconds / 10 : 0, 30), preferredTimescale: 600)
        guard let frame = try? await generator.image(at: at).image else {
            return PreviewContent(meta: meta, body: .note("No frame to show. Press O to play it."))
        }
        return PreviewContent(meta: meta + " · O plays", body: .picture(PreviewPicture(image: frame)))
    }

    // Quick Look takes only a path, so it gets a private copy of the bytes that
    // were checked, never the name in the scanned folder.
    private static func thumbnail(_ file: OpenFile, named suffix: String, side: Int) async -> PreviewPicture? {
        guard file.info.st_size <= peekLimit, let data = file.read(limit: Int(peekLimit)) else { return nil }
        guard let copy = copies.add(data, named: suffix) else { return nil }
        defer { copies.remove(copy) }
        guard !Task.isCancelled else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: copy, size: CGSize(width: side, height: side),
                                                   scale: 1, representationTypes: .thumbnail)
        let found = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        return found.map { PreviewPicture(image: $0.cgImage) }
    }

    static let copies = Copies()
    static func removeCopies() { copies.close() }

    // The private copies in use, so that quitting can remove them too.
    final class Copies: @unchecked Sendable {
        private let lock = NSLock()
        private var folders = Set<URL>()
        private var closed = false

        func add(_ data: Data, named suffix: String) -> URL? {
            lock.withLock {
                guard !closed else { return nil }
                let manager = FileManager.default
                let folder = manager.temporaryDirectory
                    .appendingPathComponent("DiskTide-thumbnail-\(UUID())", isDirectory: true)
                guard (try? manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])) != nil else { return nil }
                let copy = folder.appendingPathComponent("file").appendingPathExtension(suffix)
                guard (try? data.write(to: copy)) != nil else {
                    try? manager.removeItem(at: folder)
                    return nil
                }
                folders.insert(folder)
                return copy
            }
        }
        func remove(_ copy: URL) {
            lock.withLock {
                let folder = copy.deletingLastPathComponent()
                try? FileManager.default.removeItem(at: folder)
                folders.remove(folder)
            }
        }
        func close() {
            lock.withLock {
                closed = true
                for folder in folders { try? FileManager.default.removeItem(at: folder) }
                folders = []
            }
        }
    }

    static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // What the view under the list leaves alone until asked: a file that came
    // from somewhere else should not reach a decoder just by being passed over,
    // and a huge one should not start decoding.
    static let peekLimit: Int64 = 50_000_000
    static func held(_ url: URL) -> String? {
        var info = stat()
        // Online-only files are never read, and loading says so.
        if lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) != 0 { return nil }
        guard let file = OpenFile(url) else { return unchecked }
        return held(file)
    }

    private static let unchecked = "Could not check this file. Press Space to preview it."

    // Anything but a clear "not marked" holds the file back.
    private static func held(_ file: OpenFile) -> String? {
        if fgetxattr(file.descriptor, "com.apple.quarantine", nil, 0, 0, 0) >= 0 {
            return "Downloaded file. Press Space to preview it."
        }
        if errno != ENOATTR { return unchecked }
        if file.info.st_size > peekLimit {
            return "Large file (\(ByteText.short(file.info.st_size))). Press Space to preview it."
        }
        return nil
    }

    // "Open" hands a file to another app, so it takes a list of types that are
    // only viewed there. Everything else stays in Finder.
    // Older Office formats and the broad spreadsheet and presentation types are
    // left off: they can carry macros.
    private static let viewable: [UTType] = [.image, .audiovisualContent, .pdf, .plainText, .sourceCode, .json, .yaml,
                                             .rtf, .commaSeparatedText, .tabSeparatedText]
        + ["docx", "xlsx", "pptx", "pages", "numbers", "key"].compactMap { UTType(filenameExtension: $0) }
    // Types on that list which run scripts or macros where they open.
    private static let refused: Set<String> = ["command", "tool", "terminal", "svg", "svgz"]

    static func openable(_ url: URL) -> Bool {
        var info = stat()
        // Opening an online-only file would download it.
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0, OpenFile(url) != nil,
              let type = UTType(filenameExtension: url.pathExtension),
              !refused.contains(url.pathExtension.lowercased()),
              ![UTType.script, .executable, .application, .shellScript].contains(where: type.conforms) else { return false }
        return viewable.contains(where: type.conforms)
    }
}
