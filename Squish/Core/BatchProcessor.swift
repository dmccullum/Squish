import Foundation

/// Compresses a planned batch off the main actor. The window (`JobRunner`) and
/// the Squish Images shortcut both call `process`, so a batch is squished the
/// same way wherever it comes from: the match-quality strategy, the concurrency
/// limit, and keeping the original bytes when re-encoding would only grow them.
nonisolated enum BatchProcessor {
    /// One planned file: where it comes from, its format, and where it is written.
    struct Job: Sendable {
        let source: URL
        let format: OutputFormat
        let destination: URL?
    }

    static func process(
        jobs: [Job],
        request: CompressionRequest,
        strategy: CompressionStrategy,
        progress: @escaping @Sendable (Int, Int, String) async -> Void
    ) async -> [JobResult] {
        let total = jobs.count

        // "Match quality across batch": find the quality that lands the largest
        // (heaviest) image on target, then reuse it for everyone.
        let overrideQuality: Double?
        if strategy == .matchQuality, request.sizeTargetEnabled, jobs.count > 1,
           let heaviest = jobs.max(by: { fileSize($0.source) < fileSize($1.source) }) {
            overrideQuality = (try? ImageCompressor.compress(source: heaviest.source, request: request))?.qualityUsed
        } else {
            overrideQuality = nil
        }

        let maxConcurrent = max(1, ProcessInfo.processInfo.activeProcessorCount)
        var collected: [JobResult] = []
        var index = 0

        await withTaskGroup(of: JobResult.self) { group in
            func addNext() {
                guard index < jobs.count, !Task.isCancelled else { return }
                let job = jobs[index]
                index += 1
                group.addTask { processOne(job, request: request, overrideQuality: overrideQuality) }
            }
            for _ in 0..<min(maxConcurrent, jobs.count) { addNext() }
            for await result in group {
                collected.append(result)
                await progress(collected.count, total, result.name)
                addNext()
            }
        }

        return collected.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func processOne(_ job: Job, request: CompressionRequest, overrideQuality: Double?) -> JobResult {
        let fm = FileManager.default
        var result = JobResult(source: job.source, status: .success)
        result.originalBytes = fileSize(job.source)

        guard let dest = job.destination else {
            result.status = .failed("No output location.")
            return result
        }

        do {
            let output = try ImageCompressor.compress(source: job.source, request: request, overrideQuality: overrideQuality)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)

            let unchangedDimensions = output.finalSize == output.originalSize
            let wouldGrow = output.data.count >= result.originalBytes && result.originalBytes > 0

            if wouldGrow, unchangedDimensions, sameFormat(job.source, output.format) {
                // Re-encoding would only bloat it — keep the original bytes.
                try Data(contentsOf: job.source).write(to: dest, options: .atomic)
                result.finalBytes = result.originalBytes
                result.note = "Already optimized — kept original"
            } else {
                try output.data.write(to: dest, options: .atomic)
                result.finalBytes = output.data.count
                result.note = wouldGrow ? "Larger as \(output.format.displayName)" : output.note
            }
            result.output = dest
            result.originalSize = output.originalSize
            result.finalSize = output.finalSize
            result.status = .success
        } catch {
            result.status = .failed(error.localizedDescription)
        }
        return result
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }

    private static func sameFormat(_ url: URL, _ format: OutputFormat) -> Bool {
        let ext = url.pathExtension.lowercased()
        switch format {
        case .jpeg: return ext == "jpg" || ext == "jpeg"
        case .heic: return ext == "heic" || ext == "heif"
        }
    }

    /// Jobs for a shortcut run: each source gets its own folder under `folder`,
    /// so two files with the same name can't collide, and keeps its name plus
    /// `suffix`, like a single-file drop.
    static func jobs(for sources: [URL], in folder: URL, request: CompressionRequest, suffix: String) -> [Job] {
        let format = ImageCompressor.resolveFormat(request: request)
        return sources.map { source in
            let name = source.deletingPathExtension().lastPathComponent + suffix + "." + format.fileExtension
            let destination = folder
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent(name)
            return Job(source: source, format: format, destination: destination)
        }
    }

    /// Squishes `sources` into `folder` for the Squish Images shortcut, with the
    /// same `process` the window uses. The results are in `process`'s order.
    static func squish(_ sources: [URL], into folder: URL, request: CompressionRequest,
                       strategy: CompressionStrategy, suffix: String) async -> [JobResult] {
        let jobs = jobs(for: sources, in: folder, request: request, suffix: suffix)
        return await process(jobs: jobs, request: request, strategy: strategy) { _, _, _ in }
    }
}
