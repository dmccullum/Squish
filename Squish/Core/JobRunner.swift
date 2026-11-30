import AppKit
import DMKit
import Observation
import UniformTypeIdentifiers

/// Orchestrates a batch squish: expands the drop, plans destinations,
/// compresses concurrently, and publishes progress + results to the UI.
@Observable
final class JobRunner {
    var isRunning = false
    var progress: Double = 0
    var currentFile = ""
    var totalFiles = 0
    var results: [JobResult] = []
    var hasFinished = false
    var revealRoot: URL?
    var emptyDrop = false
    var completed = 0
    var wasCancelled = false
    /// Counts batches that started work, so the window can act out each one
    /// even when it finishes before the window next draws.
    private(set) var batches = 0

    @ObservationIgnored private let fm = FileManager.default
    @ObservationIgnored private var task: Task<Void, Never>?

    /// The single entry point for files from anywhere: drops, ⌘O, the Dock,
    /// Open With and the Services menu.
    func accept(_ urls: [URL], settings: SquishSettings) {
        guard !isRunning else { NSSound.beep(); return }
        guard let input = DropInput.classify(urls) else { return }
        run(input: input, settings: settings)
    }

    /// Asks for images or folders in a sheet on the command window, then squishes
    /// them. File ▸ Squish Images… and the Dock menu both run this.
    func chooseAndSquish(settings: SquishSettings) async {
        let urls = await Platform.chooseInputs(in: Platform.commandWindow)
        guard !urls.isEmpty else { return }
        if hasFinished { reset() }
        accept(urls, settings: settings)
    }

    func cancel() {
        task?.cancel()
    }

    func run(input: DropInput, settings: SquishSettings) {
        guard !isRunning else { return }
        let playSound = settings.playSound

        let request = CompressionRequest(settings)
        let strategy = settings.strategy
        let config = OutputConfig(settings)
        let sources = JobRunner.expand(input, fm: fm)

        guard !sources.isEmpty else {
            results = []
            emptyDrop = true
            hasFinished = true
            revealRoot = nil
            return
        }

        let planner = OutputPlanner(input: input, config: config)
        revealRoot = planner.revealRoot

        let jobs: [BatchProcessor.Job] = sources.map { source in
            let format = ImageCompressor.resolveFormat(request: request)
            return BatchProcessor.Job(source: source, format: format, destination: planner.destination(for: source, format: format))
        }

        emptyDrop = false
        hasFinished = false
        wasCancelled = false
        batches += 1
        isRunning = true
        progress = 0
        completed = 0
        totalFiles = jobs.count
        results = []
        currentFile = jobs.first?.source.lastPathComponent ?? ""
        // Drops a ✓ left from a batch that finished in the background.
        DockBadge.shared.clear()
        updateDockTile()

        task = Task.detached(priority: .userInitiated) {
            let collected = await BatchProcessor.process(jobs: jobs, request: request, strategy: strategy) { done, total, name in
                await MainActor.run {
                    self.completed = done
                    self.progress = Double(done) / Double(max(total, 1))
                    self.currentFile = name
                    self.updateDockTile()
                }
            }
            let cancelled = Task.isCancelled
            await MainActor.run {
                self.results = collected
                self.wasCancelled = cancelled
                self.isRunning = false
                self.hasFinished = true
                self.progress = 1
                self.task = nil
                self.finish(playSound: playSound, cancelled: cancelled)
            }
        }
    }

    // MARK: - Dock & sound

    /// A multi-file batch shows its progress on the Dock icon as a bar and a
    /// done/total badge, whether or not Squish is in front.
    private func updateDockTile() {
        guard isRunning, totalFiles > 1 else { return }
        DockProgress.shared.show(progress)
        DockBadge.shared.show("\(completed)/\(totalFiles)")
    }

    private func finish(playSound: Bool, cancelled: Bool) {
        DockProgress.shared.hide()
        DockBadge.shared.clear()
        guard !cancelled else { return }
        if playSound { NSSound(named: "Pop")?.play() }
        if !NSApp.isActive {
            // Let people know a long batch finished while they were elsewhere.
            // DockBadge clears the ✓ when Squish is activated.
            DockBadge.shared.showWhileInactive("✓")
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    func reset() {
        results = []
        hasFinished = false
        emptyDrop = false
        wasCancelled = false
        progress = 0
        completed = 0
        currentFile = ""
        revealRoot = nil
    }

    /// Successfully written files, for Show in Finder.
    var outputs: [URL] { results.filter(\.isSuccess).compactMap(\.output) }

    // MARK: - Expansion

    private nonisolated static func expand(_ input: DropInput, fm: FileManager) -> [URL] {
        switch input {
        case .single(let url):
            return isImage(url) ? [url] : []
        case .group(let urls):
            return urls.flatMap { url -> [URL] in
                url.isDirectory ? imagesInDirectory(url, fm: fm) : (isImage(url) ? [url] : [])
            }
        case .folder(let url):
            return imagesInDirectory(url, fm: fm)
        }
    }

    private nonisolated static func imagesInDirectory(_ dir: URL, fm: FileManager) -> [URL] {
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var found: [URL] = []
        for case let url as URL in enumerator where isImage(url) {
            found.append(url)
        }
        return found
    }

    private nonisolated static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image)
    }
}
