import Foundation
import Testing
@testable import VFlowCore

@Suite struct ScreenshotCompositionTests {
    private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> ShotRect {
        ShotRect(minX: x, minY: y, width: w, height: h)
    }

    @Test func frameCentersNativePixelsAndRoundsMarginOutward() throws {
        let layout = try #require(ScreenshotFrameLayout.make(width: 201, height: 120, scale: 1.5,
                                                             backdrop: ScreenshotBackdrop(aspect: .square, margin: 11, corner: 14)))
        #expect(layout.width == 235 && layout.height == 235)
        #expect(layout.image == rect(17, 57, 201, 120))
        #expect(layout.cornerRadius == 21 && layout.shadowRadius > 0)
        let landscape = try #require(ScreenshotFrameLayout.make(width: 160, height: 101, scale: 2,
                                                                backdrop: ScreenshotBackdrop(aspect: .landscape, margin: 0, corner: 64, shadow: false)))
        #expect(landscape.width == 180 && landscape.height == 101)
        #expect(landscape.image == rect(10, 0, 160, 101))
        #expect(landscape.cornerRadius == 50.5 && landscape.shadowRadius == 0)
        #expect(ScreenshotFrameLayout.make(width: 500, height: 30_000, scale: 1,
                                          backdrop: ScreenshotBackdrop(aspect: .landscape)) == nil)
    }

    @Test func fitChoosesLargestQuarterPointThatFitsBothDimensions() {
        #expect(ScreenshotTextFit.fontSize(maximum: 18) { size in 8 * size <= 51 && 2 * size <= 16 } == 6.25)
        #expect(ScreenshotTextFit.fontSize(maximum: 9) { _ in true } == 9)
        #expect(ScreenshotTextFit.fontSize(maximum: 16) { $0 < 0.25 } == nil)
    }

    @Test func onlyUnambiguousCompleteHTTPAddressesAreOfferedForOpening() {
        let allowed = "https://example.org:8443/vi?a=1%202#phu-luc"
        #expect(ScreenshotCodeLink.webURL(for: allowed)?.absoluteString == allowed)
        #expect(ScreenshotCodeLink.webURL(for: "HTTP://example.org/") != nil)
        for invalid in ["example.org", "https:example.org", "https:///path", "vflow://start", "javascript:alert(1)",
                        "file:///tmp/a", "mailto:a@example.org", " https://example.org", "https://example.org/\nextra",
                        "https://visible.example@actual.example/", "https://example.org\\@evil.test/",
                        "https://example.org/%", "https://example.org/\u{202E}ing"] {
            #expect(ScreenshotCodeLink.webURL(for: invalid) == nil, "Địa chỉ không rõ: \(invalid)")
        }
    }

    @Test func irregularGeometryIsNotOfferedAsATable() {
        let lines = [OCRBox(text: "Dòng một liền nhau", x: 0.10, y: 0.7, width: 0.8, height: 0.08),
                     OCRBox(text: "Dòng hai cũng chỉ có một cột", x: 0.15, y: 0.5, width: 0.7, height: 0.08)]
        #expect(ScreenshotOCRTable.infer(lines) == nil)
        let scattered = [word("Tên", 0.1, 0.8, 0.14), word("Giá", 0.6, 0.8, 0.12),
                         word("Chỗ khác", 0.34, 0.6, 0.13), word("100", 0.84, 0.6, 0.1)]
        #expect(ScreenshotOCRTable.infer(scattered) == nil)
    }

    @Test func tableKeepsBlankCellsAndAlignsRightJustifiedNumbers() throws {
        let boxes = [word("Nâu", 0.19, 0.6, 0.08), word("12", 0.70, 0.8, 0.08),
                     word("Xanh", 0.10, 0.8, 0.08), word("Khay", 0.10, 0.6, 0.07),
                     word("4", 0.74, 0.6, 0.04), word("Đỏ|trắng", 0.10, 0.4, 0.22)]
        let table = try #require(ScreenshotOCRTable.infer(boxes))
        #expect(table.tsv == "Xanh\t12\nKhay Nâu\t4\nĐỏ|trắng\t")
        #expect(table.markdown == "|  |  |\n| --- | --- |\n| Xanh | 12 |\n| Khay Nâu | 4 |\n| Đỏ\\|trắng |  |")
    }

    private func word(_ text: String, _ x: Double, _ y: Double, _ width: Double) -> OCRBox {
        OCRBox(text: text, x: x, y: y, width: width, height: 0.05)
    }
}

@Suite struct ScreenshotEditableDocumentTests {
    // PNG 1×1 thật; không chứa dữ liệu người dùng.
    private let sample = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jVZkAAAAASUVORK5CYII=")!
    private let rect = ShotRect(minX: 1, minY: 2, width: 3, height: 4)

    private var document: ScreenshotDocument {
        ScreenshotDocument(originalPNG: sample, scale: 2, annotations: [
            Annotation(shape: .mosaic(rect), color: .black, width: .large),
            Annotation(shape: .spotlight(rect), color: .blue, width: .small),
            Annotation(shape: .translatedText("Bản dịch", rect: rect), color: .white, width: .medium, group: 8),
            Annotation(shape: .redact(rect.offsetBy(dx: 3, dy: 0)), color: .black, width: .medium, group: 8)
        ], backdrop: ScreenshotBackdrop(fill: .ocean, aspect: .portrait))
    }

    @Test func restoresAnnotationsWithGroupsAndRefusesUnknownVersion() throws {
        let data = try document.encode()
        #expect(try ScreenshotDocument.decode(data) == document)
        let unknown = try PropertyListSerialization.data(fromPropertyList: ["version": 99], format: .binary, options: 0)
        #expect(throws: ScreenshotDocument.Failure.unsupportedVersion) { try ScreenshotDocument.decode(unknown) }
        var stack = AnnotationStack(restoring: try ScreenshotDocument.decode(data).annotations)
        #expect({ stack.undo() }())
        #expect(stack.items == Array(document.annotations.prefix(2)))
        #expect({ stack.redo() }())
        #expect(stack.items == document.annotations)
    }

    @Test func removingAndEditingOneRestoredAnnotationCanBeUndoneWithoutLosingNeighbors() {
        var stack = AnnotationStack(restoring: document.annotations)
        let revised = Annotation.Shape.translatedText("Chữ khác", rect: rect)
        stack.replace(at: 2, with: revised)
        stack.replace(at: 0, with: nil)
        #expect(stack.items[1].shape == revised && stack.items[0].shape == .spotlight(rect))
        #expect({ stack.undo() }())
        #expect(stack.items[0].shape == .mosaic(rect) && stack.items[2].shape == revised)
        #expect({ stack.undo() }())
        #expect(stack.items == document.annotations)
        #expect({ stack.redo() }())
        #expect(stack.items[2].shape == revised)
    }

    private func editableURL(for png: URL) -> URL {
        png.deletingLastPathComponent().appendingPathComponent(".\(png.deletingPathExtension().lastPathComponent).vflowshot")
    }

    @Test func historyKeepsOriginalPrivateAndPrunesItWithThePNG() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vflow-shot-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScreenshotHistoryStore(directory: dir)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let png = try store.add(png: sample, document: document, at: date)
        let original = editableURL(for: png)
        let attributes = try FileManager.default.attributesOfItem(atPath: original.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try store.editableDocument(for: png) == document)
        let encodedSize = try document.encode().count
        #expect(store.totalBytes() == sample.count + encodedSize)
        #expect(try Data(contentsOf: png) == sample)
        let outsideDirectory = dir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: false)
        let outside = outsideDirectory.appendingPathComponent(png.lastPathComponent)
        try sample.write(to: outside)
        try document.encode().write(to: editableURL(for: outside))
        #expect(try store.editableDocument(for: outside) == nil)

        #expect(store.prune(policy: .default, now: date.addingTimeInterval(8 * 86_400)) == 1)
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(!FileManager.default.fileExists(atPath: png.path))
    }

    @Test func disablingHistoryDeletesOnlyEditingDataAndSweepsOrphans() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vflow-shot-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScreenshotHistoryStore(directory: dir)
        let png = try store.add(png: sample, document: document)
        store.removeEditableDocuments()
        #expect(try store.editableDocument(for: png) == nil)
        #expect(try Data(contentsOf: png) == sample)
        let other = try store.add(png: sample, document: document)
        try FileManager.default.removeItem(at: other)
        _ = store.prune(policy: .default)
        #expect(!FileManager.default.fileExists(atPath: editableURL(for: other).path))
        let final = try store.add(png: sample, document: document)
        #expect(store.removeAll() == 2)
        #expect(!FileManager.default.fileExists(atPath: editableURL(for: final).path))
    }
}
