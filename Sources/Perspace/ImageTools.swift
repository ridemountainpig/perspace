import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Converting and shrinking images, and combining images and PDFs into one PDF. The originals are never changed:
/// every result is a new file next to them. Everything here is safe to run in the background.
enum ImageTools {
    enum Format {
        case jpeg, png
        var fileExtension: String { self == .jpeg ? "jpg" : "png" }
        fileprivate var type: CFString { (self == .jpeg ? UTType.jpeg : UTType.png).identifier as CFString }
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// GIFs are left out: converting would keep only the first frame of an animation
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "webp", "avif"]

    static func isImage(_ url: URL) -> Bool { imageExtensions.contains(url.pathExtension.lowercased()) }
    static func isPDF(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pdf" }

    // MARK: - Convert and shrink

    /// Writes a converted copy next to the image and returns it. With maxPixel, the longer side is at most that long; an image that's
    /// already small enough isn't copied (returns nil). format nil keeps PNG as PNG and turns everything else into JPEG.
    static func convert(_ url: URL, to format: Format?, maxPixel: Int? = nil) throws -> URL? {
        let source = try open(url)
        guard CGImageSourceGetCount(source) == 1 || !isTIFF(url) else {
            throw Failure(L("“%@” has several pages, so it can't be converted", url.lastPathComponent))
        }
        if let maxPixel, format == nil, try longestSide(of: source, url) <= maxPixel { return nil }
        let target = format ?? (url.pathExtension.lowercased() == "png" ? .png : .jpeg)
        let data = try encode(source, url, as: target, maxPixel: maxPixel, keepingMetadata: true)
        let name = url.deletingPathExtension().lastPathComponent + "." + target.fileExtension
        return try write(data, named: name, in: url.deletingLastPathComponent())
    }

    private static func isTIFF(_ url: URL) -> Bool { ["tif", "tiff"].contains(url.pathExtension.lowercased()) }

    private static func unreadable(_ url: URL) -> Failure { Failure(L("“%@” can't be read", url.lastPathComponent)) }

    private static func open(_ url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { throw unreadable(url) }
        return source
    }

    private static func longestSide(of source: CGImageSource, _ url: URL, page: Int = 0) throws -> Int {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, page, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else {
            throw unreadable(url)
        }
        return max(width, height)
    }

    /// The pixels, upright (the camera's rotation applied) and never enlarged
    private static func pixels(_ source: CGImageSource, _ url: URL, page: Int = 0, maxPixel: Int?) throws -> CGImage {
        let longest = try longestSide(of: source, url, page: page)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longest, maxPixel ?? longest),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, page, options as CFDictionary) else { throw unreadable(url) }
        return image
    }

    private static func encode(_ source: CGImageSource, _ url: URL, page: Int = 0, as format: Format, maxPixel: Int?,
                               keepingMetadata: Bool) throws -> Data {
        var image = try pixels(source, url, page: page, maxPixel: maxPixel)
        if format == .jpeg { image = opaque(image) }
        var properties: [CFString: Any] = [:]
        if keepingMetadata, let original = CGImageSourceCopyPropertiesAtIndex(source, page, nil) as? [CFString: Any] {
            // Date, camera, location… stay; what described the old pixels doesn't
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary] {
                properties[key] = original[key]
            }
            if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = nil
                exif[kCGImagePropertyExifPixelYDimension] = nil
                properties[kCGImagePropertyExifDictionary] = exif
            }
            if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        properties[kCGImagePropertyOrientation] = 1
        if format == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = 0.85 }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type, 1, nil) else { throw unreadable(url) }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw unreadable(url) }
        return data as Data
    }

    /// JPEG has no transparency: put the image on white, or see-through parts would turn black
    private static func opaque(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: own ?? sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage() ?? image
    }

    /// Never overwrites: a name that's taken gets a number
    private static func write(_ data: Data, named name: String, in dir: URL) throws -> URL {
        let target = FileOperationCenter.uniqueDestination(for: name, in: dir)
        do {
            try data.write(to: target, options: .withoutOverwriting)
        } catch {
            // A full disk leaves part of the file behind (but a file someone else just put there isn't ours to delete)
            if (error as? CocoaError)?.code != .fileWriteFileExists { try? FileManager.default.removeItem(at: target) }
            throw error
        }
        return target
    }

    // MARK: - Combine into a PDF

    /// A4's longer side: an image page has the image's proportions at about that size, so it doesn't dwarf the pages of a document
    private static let pageSide: CGFloat = 842
    /// Enough for a sharp print at that size, without a 50 MB file for a few photos
    private static let pagePixels = 3000

    /// Combines PDFs and images, in this order, into a new PDF next to the first one.
    /// If any of them can't be read it throws and makes nothing, so no page goes missing unnoticed. Returns nil if cancelled.
    static func combine(_ urls: [URL], named name: String, isCancelled: () -> Bool = { false },
                        progress: (Double) -> Void = { _ in }) throws -> URL? {
        guard let first = urls.first else { return nil }
        let result = PDFDocument()
        // A page may read from its document until the result is written
        var sources: [PDFDocument] = []
        for (i, url) in urls.enumerated() {
            if isCancelled() { return nil }
            try autoreleasepool {
                let documents: [PDFDocument]
                if isPDF(url) { documents = [try pdf(at: url)] } else { documents = try imagePages(url) }
                for document in documents {
                    sources.append(document)
                    for n in 0..<document.pageCount {
                        guard let page = document.page(at: n)?.copy() as? PDFPage else { throw unreadable(url) }
                        result.insert(page, at: result.pageCount)
                    }
                }
            }
            progress(Double(i + 1) / Double(urls.count))
        }
        guard let data = withExtendedLifetime(sources, { result.dataRepresentation() }) else { throw unreadable(first) }
        if isCancelled() { return nil }
        return try write(data, named: name + ".pdf", in: first.deletingLastPathComponent())
    }

    private static func pdf(at url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw unreadable(url) }
        guard !document.isLocked else { throw Failure(L("“%@” is protected with a password", url.lastPathComponent)) }
        return document
    }

    /// One page per image; a scanned TIFF can hold several
    private static func imagePages(_ url: URL) throws -> [PDFDocument] {
        let source = try open(url)
        return try (0..<(isTIFF(url) ? CGImageSourceGetCount(source) : 1)).map { page in
            // Drawn from JPEG data, which the PDF stores as it is; plain pixels would take many times the space
            let jpeg = try encode(source, url, page: page, as: .jpeg, maxPixel: pagePixels, keepingMetadata: false)
            guard let provider = CGDataProvider(data: jpeg as CFData),
                  let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                throw unreadable(url)
            }
            let scale = pageSide / CGFloat(max(image.width, image.height))
            var box = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            let data = NSMutableData()
            guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
                throw unreadable(url)
            }
            context.beginPDFPage(nil)
            context.draw(image, in: box)
            context.endPDFPage()
            context.closePDF()
            guard let document = PDFDocument(data: data as Data) else { throw unreadable(url) }
            return document
        }
    }
}
