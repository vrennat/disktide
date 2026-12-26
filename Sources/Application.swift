import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let explorer = Explorer()
    private(set) var window: NSWindow!
    let smoke: Bool
    init(smoke: Bool) { self.smoke = smoke }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1090, height: 700),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "DiskTide"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WindowView(model: explorer))
        window.setContentSize(NSSize(width: 1090, height: 700))
        window.contentMinSize = NSSize(width: 890, height: 560)
        window.center()
        if smoke {
            window.contentView?.layoutSubtreeIfNeeded()
            explorer.start(Bundle.main.bundleURL)
            Task { await checkLaunch() }
        } else {
            if Command.installed(Bundle.main.bundleURL), let executable = Bundle.main.executableURL {
                Command.link(to: executable)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // Runs only when invoked explicitly by smoke.sh. No activation or Finder
    // events. Measure the signed bundle itself, then exercise the live view model.
    private func checkLaunch() async {
        for _ in 0..<200 {
            if let tree = explorer.tree {
                guard !tree.partial, tree.stats.files > 0, tree.stats.usage.logical > 0,
                      let contents = tree.items[0].children.first(where: { tree.items[$0].kind == .folder })
                else { print("FAIL: bundle scan"); exit(1) }
                window.contentView?.layoutSubtreeIfNeeded()
                explorer.visit(contents)
                explorer.measure = .logical
                window.contentView?.layoutSubtreeIfNeeded()
                guard explorer.navigation.current == contents else { exit(1) }
                explorer.back()
                guard explorer.navigation.current == 0 else { exit(1) }
                print("PASS: AppKit launch, hosted view, async bundle scan (\(tree.stats.files) files), drill, size switch, back")
                NSApp.terminate(nil)
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        print("FAIL: launch timed out")
        exit(1)
    }

    private func installMenus() {
        let menu = NSMenu()
        func section(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: name)
            item.submenu = submenu
            menu.addItem(item)
            return submenu
        }
        let app = section("DiskTide")
        app.addItem(withTitle: "About DiskTide", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide DiskTide", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit DiskTide", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = section("File")
        file.addItem(withTitle: "Choose Folder or Volume…", action: #selector(choose), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Scan Startup Data", action: #selector(scanData), keyEquivalent: "d").target = self
        file.addItem(withTitle: "Rescan", action: #selector(rescan), keyEquivalent: "r").target = self
        file.addItem(withTitle: "Show in Finder", action: #selector(reveal), keyEquivalent: "j").target = self
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = section("Edit")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = section("View")
        view.addItem(withTitle: "Back", action: #selector(back), keyEquivalent: "[").target = self
        view.addItem(withTitle: "Scan Report…", action: #selector(report), keyEquivalent: "i").target = self
        let windows = section("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }

    @objc private func choose() { explorer.choose() }
    @objc private func scanData() { explorer.scanData() }
    @objc private func rescan() { explorer.rescan() }
    @objc private func back() { explorer.back() }
    @objc private func reveal() { explorer.reveal(explorer.navigation.selection ?? explorer.navigation.current) }
    @objc private func report() { explorer.reportOpen = true }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard explorer.progress == nil, !explorer.reportOpen else { return false }
        if item.action == #selector(choose) || item.action == #selector(scanData) { return true }
        if item.action == #selector(back) { return explorer.navigation.canGoBack }
        return explorer.tree != nil
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { explorer.cancel() }
}
