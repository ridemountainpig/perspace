import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import Perspace

/// The buttons at the top right of the file area, and what the image and PDF ones make
final class QuickActionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sftests-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Settings

    private func decode(_ json: String) throws -> AppState {
        lossyDecodeSkipped = 0
        return try JSONDecoder().decode(AppState.self, from: Data(json.utf8))
    }

    func testSettingsFromBeforeQuickActionsGetTheStandardOnes() throws {
        XCTAssertEqual(try decode("{}").quickActions, [.airDrop, .moveToWorkspace])
        XCTAssertEqual(try decode(#"{"quickActions": []}"#).quickActions, [], "All removed on purpose")
    }

    func testDamagedSettingsKeepWhatIsKnown() throws {
        let s = try decode(#"{"quickActions": ["compress", "fromTheFuture", "compress", "airDrop", "copyPath", "openWith"]}"#)
        XCTAssertEqual(s.quickActions, [.compress, .airDrop, .copyPath])
        XCTAssertEqual(lossyDecodeSkipped, 1)
    }

    // MARK: Buttons

    func testAppliesTo() {
        func urls(_ names: String...) -> Set<URL> { Set(names.map { URL(fileURLWithPath: "/x/\($0)") }) }
        XCTAssertTrue(QuickAction.convertImages.applies(to: urls("a.HEIC", "b.txt")))
        XCTAssertFalse(QuickAction.convertImages.applies(to: urls("b.txt", "c.gif")))
        XCTAssertTrue(QuickAction.combinePDF.applies(to: urls("a.pdf", "b.jpg")))
        XCTAssertFalse(QuickAction.combinePDF.applies(to: urls("a.pdf")), "One PDF has nothing to be combined with")
        XCTAssertFalse(QuickAction.combinePDF.applies(to: urls("a.pdf", "b.txt")))
        XCTAssertFalse(QuickAction.compress.applies(to: []))
    }

    func testNarrowBarUsesOneButton() {
        func fit(_ width: CGFloat, split: Bool = false) -> Bool {
            QuickActionButtons.fit(3, width: width, sidebarButton: false, closeButton: split, filter: false)
        }
        XCTAssertTrue(fit(640))
        XCTAssertFalse(fit(300, split: true), "The narrowest pane of a split")
    }

    // MARK: Images

    private func makeImage(_ name: String, _ width: Int, _ height: Int, type: UTType, orientation: Int = 1, alpha: Bool = false) throws -> URL {
        let info: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue))
        if !alpha {
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let url = dir.appendingPathComponent(name)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func read(_ url: URL) throws -> (image: CGImage, orientation: Int, type: String?) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)), info?[kCGImagePropertyOrientation] as? Int ?? 1,
                CGImageSourceGetType(source) as String?)
    }

    func testConvertKeepsTheOriginalAndNeverOverwrites() throws {
        let png = try makeImage("a.png", 40, 20, type: .png)
        let before = try Data(contentsOf: png)
        let first = try XCTUnwrap(ImageTools.convert(png, to: .jpeg)), second = try XCTUnwrap(ImageTools.convert(png, to: .jpeg))
        XCTAssertEqual([first, second].map(\.lastPathComponent), ["a.jpg", "a 2.jpg"])
        XCTAssertEqual(try Data(contentsOf: png), before)
        let result = try read(first)
        XCTAssertEqual(result.type, UTType.jpeg.identifier)
        XCTAssertEqual([result.image.width, result.image.height], [40, 20])
    }

    /// Phone photos are stored sideways with a rotation note: the result is upright without the note
    func testRotationIsApplied() throws {
        let photo = try makeImage("photo.jpg", 40, 20, type: .jpeg, orientation: 6)
        let result = try read(try XCTUnwrap(ImageTools.convert(photo, to: .png)))
        XCTAssertEqual([result.image.width, result.image.height], [20, 40])
        XCTAssertEqual(result.orientation, 1)
    }

    func testTransparencyBecomesWhiteInJPEG() throws {
        let clear = try makeImage("clear.png", 16, 16, type: .png, alpha: true)
        let image = try read(try XCTUnwrap(ImageTools.convert(clear, to: .jpeg))).image
        let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 8, y: 8)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, 0.95)
        XCTAssertGreaterThan(color.greenComponent, 0.95)
    }

    func testShrink() throws {
        let big = try makeImage("big.png", 400, 100, type: .png), small = try makeImage("small.png", 40, 40, type: .png)
        let result = try XCTUnwrap(ImageTools.convert(big, to: nil, maxPixel: 200))
        XCTAssertEqual(result.lastPathComponent, "big 2.png")
        let image = try read(result).image
        XCTAssertEqual([image.width, image.height], [200, 50])
        XCTAssertNil(try ImageTools.convert(small, to: nil, maxPixel: 200), "Never enlarged or copied for nothing")
    }

    func testUnreadableImageThrows() throws {
        let fake = dir.appendingPathComponent("fake.jpg")
        try Data("not an image".utf8).write(to: fake)
        XCTAssertThrowsError(try ImageTools.convert(fake, to: .png))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["fake.jpg"])
    }

    // MARK: PDF

    func testCombineKeepsTheOrder() throws {
        let wide = try makeImage("wide.jpg", 400, 200, type: .jpeg), tall = try makeImage("tall.png", 100, 200, type: .png)
        let first = try XCTUnwrap(ImageTools.combine([wide, tall], named: "Combined"))
        XCTAssertEqual(first.lastPathComponent, "Combined.pdf")
        let all = try XCTUnwrap(ImageTools.combine([tall, first], named: "Combined"))
        XCTAssertEqual(all.lastPathComponent, "Combined 2.pdf")
        let pdf = try XCTUnwrap(PDFDocument(url: all))
        let isWide = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.bounds(for: .mediaBox) }.map { $0.width > $0.height }
        XCTAssertEqual(isWide, [false, true, false])
    }

    func testCombineMakesNothingWhenAnItemIsUnreadable() throws {
        let image = try makeImage("a.jpg", 20, 20, type: .jpeg)
        let fake = dir.appendingPathComponent("fake.pdf")
        try Data("not a pdf".utf8).write(to: fake)
        XCTAssertThrowsError(try ImageTools.combine([image, fake], named: "Combined"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Combined.pdf").path))
    }
}
