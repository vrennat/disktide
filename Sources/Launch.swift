import AppKit

@main enum DiskTide {
    @MainActor static func main() {
        // Before NSApplication, so terminal mode gets no Dock icon or window.
        if CommandLine.arguments.dropFirst().first == "--tui" {
            exit(Terminal.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(smoke: CommandLine.arguments.contains("--smoke-test"))
        app.setActivationPolicy(delegate.smoke ? .accessory : .regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
