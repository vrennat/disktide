import AppKit

@main enum DiskTide {
    @MainActor static func main() {
        // Before NSApplication, so terminal mode gets no Dock icon or window.
        if let folders = Command.terminalArguments(CommandLine.arguments) {
            exit(Terminal.run(folders))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(smoke: CommandLine.arguments.contains("--smoke-test"))
        app.setActivationPolicy(delegate.smoke ? .accessory : .regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
