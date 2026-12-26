import SwiftUI
import AppKit

// Offscreen inspection of the real hosting view; no Finder events or panels.
@main @MainActor enum Preview {
    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixture = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: fixture) }
        let root = fixture.appendingPathComponent("Field recordings", isDirectory: true)
        let paths = [
            ("Pacific/Point Reyes/Breakers.wav", 526), ("Pacific/Point Reyes/Dunes.wav", 227),
            ("Pacific/Harbor.wav", 278), ("Pacific/Gulls.wav", 165),
            ("Mountains/Granite/Reverb.aiff", 323), ("Mountains/Pine Creek.wav", 173),
            ("Mountains/First snow.wav", 127), ("Notebook/May.caf", 158), ("Notebook/July.caf", 141),
            ("Session mix.aiff", 245), ("Listening log.pdf", 131), ("Notes.md", 3)
        ]
        for (path, blocks) in paths {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: UInt8(blocks % 251), count: blocks * 1024).write(to: url)
        }
        try fm.linkItem(at: root.appendingPathComponent("Notes.md"), to: root.appendingPathComponent("Notes copy.md"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Return"), withDestinationURL: root)
        var revealed: URL?
        let model = Explorer { revealed = $0 }
        let chooser = model.makeChooser()
        guard chooser.canChooseDirectories, !chooser.canChooseFiles, !chooser.canCreateDirectories,
              !chooser.allowsMultipleSelection, !chooser.resolvesAliases else {
            throw CocoaError(.fileReadUnknown)
        }
        print("PASS: native folder chooser configuration (panel not shown)")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 700),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AnyView(WindowView(model: model)))
        window.contentView = host
        func render(_ name: String, _ width: Int, _ height: Int, dark: Bool = false) async throws {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: height))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let rect = host.bounds
            guard let rep = host.bitmapImageRepForCachingDisplay(in: rect) else { throw CocoaError(.coderInvalidValue) }
            host.cacheDisplay(in: rect, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: dir.appendingPathComponent("\(name).png"))
            print("Rendered \(name) \(rep.pixelsWide)×\(rep.pixelsHigh)")
        }
        try await render("Welcome", 890, 560)
        model.start(root)
        for _ in 0..<100 where model.tree == nil { try await Task.sleep(for: .milliseconds(30)) }
        guard let tree = model.tree, tree.stats.files == paths.count, !tree.partial,
              tree.stats.symlinks == 1, tree.stats.hardLinks == 1 else { throw CocoaError(.fileReadUnknown) }
        try await render("Results", 1090, 700)
        model.measure = .logical
        model.visit(tree.items.firstIndex(where: { $0.name == "Session mix.aiff" })!)
        try await render("Selection", 890, 560, dark: true)
        guard let selected = model.navigation.selection else { throw CocoaError(.fileReadUnknown) }
        model.reveal(selected)
        guard revealed?.path == root.appendingPathComponent("Session mix.aiff").path else {
            throw CocoaError(.fileReadUnknown)
        }
        model.visit(0)
        guard model.navigation.selection == nil,
              let nested = tree.items.firstIndex(where: { $0.name == "Point Reyes" })
        else { throw CocoaError(.fileReadUnknown) }
        model.visit(nested)
        model.reveal(model.navigation.current)
        guard revealed?.path == root.appendingPathComponent("Pacific/Point Reyes").path else {
            throw CocoaError(.fileReadUnknown)
        }
        model.back()
        guard model.navigation.current == 0 else { throw CocoaError(.fileReadUnknown) }
        print("PASS: Finder handoff URLs for file and nested folder (recording substitute), selection and Back")
        var live = ProgressInfo()
        live.entries = 174_410
        live.hardLinks = 6_212
        live.issues = 4
        live.usage = Usage(allocated: 18_190_000_000, logical: 20_140_000_000)
        live.current = "First snow.wav"
        live.leaders = ["Pacific", "Mountains", "Notebook", "Session mix.aiff", "Listening log.pdf"]
            .enumerated().map { i, name in
                let n = Int64([10_900, 4_200, 1_300, 880, 500][i]) * 1_000_000
                return Leader(name: name, usage: Usage(allocated: n, logical: n), ongoing: i == 1)
            }
        host.rootView = AnyView(Scanning(progress: live, model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.chartBG))
        try await render("Scanning", 890, 560)
        host.rootView = AnyView(WindowView(model: model))
        model.start(fixture.appendingPathComponent("Missing folder", isDirectory: true))
        for _ in 0..<100 where model.tree == nil { try await Task.sleep(for: .milliseconds(30)) }
        guard model.tree?.partial == true else { throw CocoaError(.fileReadUnknown) }
        try await render("Partial", 890, 560)
        print("PASS: offscreen screens and missing-folder handling")
    }
}
