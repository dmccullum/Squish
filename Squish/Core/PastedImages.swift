import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Images that arrive by Edit ▸ Paste: image files copied in Finder, or image
/// data such as a screenshot copied to the clipboard.
enum PastedImages {
    /// Image data types read as they are, best first.
    private static let dataTypes: [NSPasteboard.PasteboardType] = [
        .png,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
        .tiff,
    ]

    /// Image files copied in Finder. A copied file also carries its icon as
    /// image data, so when files are on the pasteboard only they count.
    static func imageFiles(on pasteboard: NSPasteboard) -> [URL]? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else { return nil }
        return urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
    }

    static func canPaste(from pasteboard: NSPasteboard) -> Bool {
        if let files = imageFiles(on: pasteboard) { return !files.isEmpty }
        return pasteboard.availableType(from: dataTypes) != nil
    }

    /// The image files on the pasteboard, or the image data written to `folder`
    /// as "Pasted Image <date>". Nil when there is no image, or it can't be written.
    static func urls(from pasteboard: NSPasteboard, savingDataTo folder: URL, date: Date = .now) -> [URL]? {
        if let files = imageFiles(on: pasteboard) { return files.isEmpty ? nil : files }
        guard let type = pasteboard.availableType(from: dataTypes),
              let data = pasteboard.data(forType: type),
              let url = write(data, to: folder, date: date) else { return nil }
        return [url]
    }

    /// Writes `data` in its own format (PNG when ImageIO can't name it) and
    /// returns the file, or nil if the data isn't an image.
    static func write(_ data: Data, to folder: URL, date: Date = .now) -> URL? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stem = "Pasted Image \(formatter.string(from: date))"

        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let bytes: Data
        let ext: String
        if let type, type.conforms(to: .image), let known = type.preferredFilenameExtension {
            bytes = data
            ext = known
        } else {
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            let png = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            bytes = png as Data
            ext = "png"
        }

        let fm = FileManager.default
        var url = folder.appendingPathComponent("\(stem).\(ext)")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem) \(n).\(ext)")
            n += 1
        }
        do {
            try bytes.write(to: url, options: .withoutOverwriting)
            return url
        } catch {
            return nil
        }
    }
}

extension JobRunner {
    func canPasteImages(from pasteboard: NSPasteboard = .general) -> Bool {
        !isRunning && PastedImages.canPaste(from: pasteboard)
    }

    /// Squishes the images on the pasteboard exactly as a drop does. Image data
    /// is first saved to Downloads. False when there is nothing to squish.
    @discardableResult
    func pasteImages(from pasteboard: NSPasteboard = .general, settings: SquishSettings) -> Bool {
        guard canPasteImages(from: pasteboard) else { return false }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        guard let urls = PastedImages.urls(from: pasteboard, savingDataTo: downloads) else { return false }
        if hasFinished { reset() }
        accept(urls, settings: settings)
        return true
    }
}
