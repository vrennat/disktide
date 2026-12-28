import AppKit
import SwiftUI

@MainActor
final class Explorer: ObservableObject {
    @Published private(set) var location: URL?
    @Published private(set) var progress: ProgressInfo?
    @Published private(set) var stopping = false
    @Published private(set) var tree: DiskTree?
    @Published private(set) var navigation = Navigation()
    @Published var measure = Measure.allocated
    @Published var reportOpen = false
    @Published var guideOpen = false

    private var worker: Task<Void, Never>?
    private var generation = 0
    private(set) var elapsed = 0.0

    var duration: String {
        if elapsed < 60 { return elapsed.formatted(.number.precision(.fractionLength(1))) + " s" }
        return "\(Int(elapsed) / 60)m \(Int(elapsed) % 60)s"
    }

    private let showInFinder: (URL) -> Void

    init(showInFinder: @escaping (URL) -> Void = {
        NSWorkspace.shared.activateFileViewerSelecting([$0])
    }) {
        self.showInFinder = showInFinder
    }

    func makeChooser() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Select a folder or volume to measure."
        panel.resolvesAliases = false
        if let location { panel.directoryURL = location }
        return panel
    }

    func choose() {
        guard worker == nil else { return }
        let panel = makeChooser()
        if panel.runModal() == .OK, let url = panel.url { start(url) }
    }

    func scanData() {
        start(URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true))
    }

    func rescan() {
        if let location { start(location) }
    }

    func start(_ url: URL) {
        guard worker == nil else { return }
        generation += 1
        let ticket = generation
        let startTime = DispatchTime.now().uptimeNanoseconds
        elapsed = 0
        location = url
        navigation = Navigation()
        tree = nil
        progress = ProgressInfo()
        stopping = false
        reportOpen = false
        let update: @Sendable @MainActor (ProgressInfo) -> Void = { [weak self] value in
            guard let self, self.generation == ticket, self.worker != nil else { return }
            self.elapsed = Double(DispatchTime.now().uptimeNanoseconds - startTime) / 1e9
            self.progress = value
        }
        let finish: @Sendable @MainActor (DiskTree) -> Void = { [weak self] result in
            guard let self, self.generation == ticket else { return }
            self.elapsed = Double(DispatchTime.now().uptimeNanoseconds - startTime) / 1e9
            self.worker = nil
            self.stopping = false
            self.progress = nil
            self.tree = result
        }
        let metric = measure
        worker = Task.detached(priority: .userInitiated) {
            let result = Scanner(measure: metric).scan(url, cancelled: { Task.isCancelled }) { value in
                Task { @MainActor in update(value) }
            }
            await finish(result)
        }
    }

    func cancel() {
        guard let worker else { return }
        stopping = true
        worker.cancel()
    }

    func visit(_ id: Int) {
        if let tree { navigation.visit(id, in: tree) }
    }

    func back() { navigation.back() }

    func reveal(_ id: Int) {
        guard let tree else { return }
        showInFinder(tree.url(id))
    }
}
