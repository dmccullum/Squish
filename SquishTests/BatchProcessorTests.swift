import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Squish

/// The shared batch path: the window and the Squish Images shortcut both run it.
@MainActor
struct BatchProcessorTests {
    /// Settings kept in a throwaway defaults suite, so the app's own are untouched.
    private func settings(_ configure: (SquishSettings) -> Void = { _ in }) -> SquishSettings {
        let suite = "SquishTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SquishSettings(defaults: defaults)
        settings.format = .jpeg
        settings.sizeTargetEnabled = false
        settings.dimensionEnabled = false
        configure(settings)
        return settings
    }

    private func workFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SquishTests \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A noisy PNG, so it is large and compresses to different sizes at different qualities.
    private func writeImage(named name: String, side: Int, in folder: URL) throws -> URL {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = UInt32(side)
        for i in 0..<(context.bytesPerRow * side) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[i] = UInt8(truncatingIfNeeded: seed >> 24)
        }
        let url = folder.appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }

    @Test func writesEachImageAsItsOwnSquishedFile() async throws {
        let work = try workFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let a = try writeImage(named: "a.png", side: 256, in: work)
        let b = try writeImage(named: "b.png", side: 128, in: work)
        let s = settings()

        let results = await BatchProcessor.squish(
            [a, b], into: work.appendingPathComponent("Out"),
            request: CompressionRequest(s), strategy: s.strategy, suffix: s.suffix)

        #expect(results.count == 2)
        #expect(results.allSatisfy { $0.isSuccess })
        let outputs = results.compactMap(\.output)
        #expect(outputs.map(\.lastPathComponent) == ["a (squished).jpg", "b (squished).jpg"])
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        // Neither original is touched or overwritten.
        #expect(FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: b.path))
    }

    @Test func sameNamedFilesDoNotCollide() async throws {
        let work = try workFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let one = work.appendingPathComponent("one", isDirectory: true)
        let two = work.appendingPathComponent("two", isDirectory: true)
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true)
        let first = try writeImage(named: "photo.png", side: 64, in: one)
        let second = try writeImage(named: "photo.png", side: 96, in: two)
        let s = settings()

        let results = await BatchProcessor.squish(
            [first, second], into: work.appendingPathComponent("Out"),
            request: CompressionRequest(s), strategy: s.strategy, suffix: s.suffix)

        let outputs = results.compactMap(\.output)
        #expect(outputs.count == 2)
        #expect(Set(outputs.map(\.path)).count == 2)
        #expect(Set(outputs.compactMap(pixelSize(of:))) == [CGSize(width: 64, height: 64), CGSize(width: 96, height: 96)])
    }

    @Test func appliesTheRecipeLikeADrop() async throws {
        let work = try workFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let big = try writeImage(named: "big.png", side: 512, in: work)
        let s = settings {
            $0.dimensionEnabled = true
            $0.dimensionMode = .maxLongSide
            $0.longSide = 200
        }

        let results = await BatchProcessor.squish(
            [big], into: work.appendingPathComponent("Out"),
            request: CompressionRequest(s), strategy: s.strategy, suffix: s.suffix)

        let output = try #require(results.first?.output)
        #expect(pixelSize(of: output) == CGSize(width: 200, height: 200))
    }

    @Test func matchQualityGivesEveryImageTheHeaviestImagesQuality() async throws {
        let work = try workFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let large = try writeImage(named: "large.png", side: 400, in: work)
        let small = try writeImage(named: "small.png", side: 100, in: work)
        let s = settings {
            $0.sizeTargetEnabled = true
            $0.sizeValue = 30
            $0.sizeUnit = .kb
        }
        let request = CompressionRequest(s)

        let matched = await BatchProcessor.squish(
            [large, small], into: work.appendingPathComponent("Matched"),
            request: request, strategy: .matchQuality, suffix: s.suffix)
        let sized = await BatchProcessor.squish(
            [large, small], into: work.appendingPathComponent("Sized"),
            request: request, strategy: .prioritizeSize, suffix: s.suffix)

        func finalBytes(_ results: [JobResult], _ name: String) -> Int {
            results.first { $0.name == name }?.finalBytes ?? 0
        }
        // The small image fits 30 KB well under its own search, but match quality
        // reuses the large image's lower quality, so it ends up no larger.
        #expect(finalBytes(matched, "small.png") <= finalBytes(sized, "small.png"))
        #expect(matched.allSatisfy { $0.isSuccess })
    }

    @Test func reportsAnUnreadableFileWithoutStoppingTheBatch() async throws {
        let work = try workFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        let good = try writeImage(named: "good.png", side: 64, in: work)
        let bad = work.appendingPathComponent("bad.png")
        try Data("not an image".utf8).write(to: bad)
        let s = settings()

        let results = await BatchProcessor.squish(
            [bad, good], into: work.appendingPathComponent("Out"),
            request: CompressionRequest(s), strategy: s.strategy, suffix: s.suffix)

        #expect(results.count == 2)
        #expect(results.first { $0.name == "good.png" }?.isSuccess == true)
        #expect(results.first { $0.name == "bad.png" }?.isSuccess == false)
    }
}
