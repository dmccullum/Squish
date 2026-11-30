import AppKit
import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Squish

@MainActor
struct PastedImagesTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SquishPasteTests \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func imageData(_ type: UTType) -> Data {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    private func pasteboard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("SquishTests-\(UUID().uuidString)"))
        board.clearContents()
        return board
    }

    @Test func namesPastedDataByDateInItsOwnFormat() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var parts = DateComponents()
        parts.year = 2026; parts.month = 11; parts.day = 30; parts.hour = 9; parts.minute = 5; parts.second = 7
        let date = Calendar(identifier: .gregorian).date(from: parts)!

        let png = try #require(PastedImages.write(imageData(.png), to: folder, date: date))
        let jpeg = try #require(PastedImages.write(imageData(.jpeg), to: folder, date: date))

        #expect(png.lastPathComponent == "Pasted Image 2026-11-30 at 09.05.07.png")
        #expect(jpeg.lastPathComponent == "Pasted Image 2026-11-30 at 09.05.07.jpeg")
    }

    @Test func pastesInTheSameSecondDoNotOverwrite() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let first = try #require(PastedImages.write(imageData(.png), to: folder, date: date))
        let second = try #require(PastedImages.write(imageData(.png), to: folder, date: date))

        #expect(first != second)
        #expect(second.deletingPathExtension().lastPathComponent.hasSuffix(" 2"))
    }

    @Test func rejectsDataThatIsNotAnImage() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(PastedImages.write(Data("hello".utf8), to: folder) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func imageDataOnThePasteboardIsSavedAndReturned() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = pasteboard()
        board.setData(imageData(.png), forType: .png)

        #expect(PastedImages.canPaste(from: board))
        let urls = try #require(PastedImages.urls(from: board, savingDataTo: folder))
        #expect(urls.count == 1)
        #expect(urls[0].deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(urls[0].pathExtension == "png")
    }

    @Test func copiedImageFilesAreUsedAsTheyAreAndNothingIsWritten() throws {
        let folder = try folder()
        let downloads = try self.folder()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: downloads)
        }
        let image = folder.appendingPathComponent("photo.png")
        try imageData(.png).write(to: image)
        let notes = folder.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: notes)
        let board = pasteboard()
        board.writeObjects([image as NSURL, notes as NSURL])

        let urls = try #require(PastedImages.urls(from: board, savingDataTo: downloads))
        #expect(urls.map(\.lastPathComponent) == ["photo.png"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
    }

    @Test func aCopiedTextFileIsNotAnImage() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let notes = folder.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: notes)
        let board = pasteboard()
        board.writeObjects([notes as NSURL])
        #expect(!PastedImages.canPaste(from: board))
    }

    @Test func anEmptyOrTextPasteboardCannotPaste() {
        let board = pasteboard()
        #expect(!PastedImages.canPaste(from: board))
        board.setString("hello", forType: .string)
        #expect(!PastedImages.canPaste(from: board))
        #expect(PastedImages.urls(from: board, savingDataTo: FileManager.default.temporaryDirectory) == nil)
    }
}
