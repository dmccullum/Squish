import AppIntents
import UniformTypeIdentifiers

// Shortcuts actions. They run inside Squish and use the recipe, strategy and
// output format that a drop uses.

struct SquishImagesIntent: AppIntent {
    static let title: LocalizedStringResource = "Squish Images"
    static let description = IntentDescription(
        "Compresses images with the recipe that’s set in Squish and returns the compressed files, named with “(squished)”.",
        categoryName: "Images"
    )

    @Parameter(
        title: "Images",
        supportedContentTypes: [.image],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var images: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("Squish \(\.$images)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("Squish Shortcuts \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let sources = try Self.sourceFiles(from: images, in: work.appendingPathComponent("In", isDirectory: true))

        // Reads the saved recipe, which is the one a drop uses.
        let settings = SquishSettings()
        let results = await BatchProcessor.squish(
            sources,
            into: work.appendingPathComponent("Out", isDirectory: true),
            request: CompressionRequest(settings),
            strategy: settings.strategy,
            suffix: settings.suffix)

        var files: [IntentFile] = []
        for result in results {
            guard result.isSuccess, let output = result.output else { continue }
            files.append(IntentFile(data: try Data(contentsOf: output),
                                    filename: output.lastPathComponent,
                                    type: UTType(filenameExtension: output.pathExtension)))
        }
        guard !files.isEmpty else {
            if case .failed(let message)? = results.first?.status { throw ShortcutError.failed(message) }
            throw ShortcutError.noImages
        }
        return .result(value: files)
    }

    /// File URLs Squish can read. Files that arrive as data only (a photo from
    /// Photos, say) are written to `folder` under their own name.
    private static func sourceFiles(from files: [IntentFile], in folder: URL) throws -> [URL] {
        var urls: [URL] = []
        for file in files {
            let name = file.fileURL?.lastPathComponent ?? file.filename
            guard UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension)?.conforms(to: .image) == true else {
                continue
            }
            if let url = file.fileURL, FileManager.default.isReadableFile(atPath: url.path) {
                urls.append(url)
                continue
            }
            let copy = folder
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent(name)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: copy)
            urls.append(copy)
        }
        guard !urls.isEmpty else { throw ShortcutError.noImages }
        return urls
    }
}

enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    case noImages
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noImages: "Squish needs at least one image."
        case .failed(let message): "Squish couldn’t compress the images. \(message)"
        }
    }
}

/// Lists the action in Spotlight and the Shortcuts app as soon as Squish is installed.
struct SquishShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SquishImagesIntent(),
            phrases: [
                "Squish images with \(.applicationName)",
                "Compress images with \(.applicationName)",
            ],
            shortTitle: "Squish Images",
            systemImageName: "arrow.down.right.and.arrow.up.left"
        )
    }
}
