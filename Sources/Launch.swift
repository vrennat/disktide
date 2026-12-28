import AppKit

@main enum DiskTide {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == PreviewProcess.flag {
            exit(PreviewProcess.serve(Array(CommandLine.arguments.dropFirst(2))))
        }
        // Before NSApplication, so terminal mode gets no Dock icon or window.
        if let folders = Command.terminalArguments(CommandLine.arguments) {
            if let first = folders.first, AgentCommand.names.contains(first) { exit(AgentCommand.run(folders)) }
            exit(Terminal.run(folders))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate(smoke: CommandLine.arguments.contains("--smoke-test"))
        app.setActivationPolicy(delegate.smoke ? .accessory : .regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
