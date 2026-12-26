import Foundation

public struct ScreenshotDocument: Equatable, Sendable {
    public var originalPNG: Data
    public var scale: Double
    public var annotations: [Annotation]
    public var backdrop: ScreenshotBackdrop?

    public init(originalPNG: Data, scale: Double, annotations: [Annotation], backdrop: ScreenshotBackdrop?) {
        self.originalPNG = originalPNG; self.scale = scale; self.annotations = annotations; self.backdrop = backdrop
    }

    private struct Header: Decodable { var version: Int }
    private struct Record: Codable {
        var version: Int
        var originalPNG: Data
        var scale: Double
        var annotations: [Annotation]
        var backdrop: ScreenshotBackdrop?
    }

    public enum Failure: Error, Equatable { case unsupportedVersion, invalidDocument }

    public func encode() throws -> Data {
        guard isValid else { throw Failure.invalidDocument }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(Record(version: 1, originalPNG: originalPNG, scale: scale,
                                         annotations: annotations, backdrop: backdrop))
    }

    public static func decode(_ data: Data) throws -> Self {
        let decoder = PropertyListDecoder()
        guard try decoder.decode(Header.self, from: data).version == 1 else { throw Failure.unsupportedVersion }
        let record = try decoder.decode(Record.self, from: data)
        let document = Self(originalPNG: record.originalPNG, scale: record.scale, annotations: record.annotations, backdrop: record.backdrop)
        guard document.isValid else { throw Failure.invalidDocument }
        return document
    }

    private var isValid: Bool {
        originalPNG.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) && (0.1...16).contains(scale)
            && annotations.count <= AnnotationStack.maxCount
            && annotations.allSatisfy { (0...1_000_000).contains($0.group) && $0.shape.validForDocument }
    }
}

extension Annotation.Shape {
    fileprivate var validForDocument: Bool {
        func point(_ p: ShotPoint) -> Bool { abs(p.x) <= 1_000_000 && abs(p.y) <= 1_000_000 }
        func rect(_ r: ShotRect) -> Bool {
            point(ShotPoint(x: r.minX, y: r.minY)) && (0...1_000_000).contains(r.width) && (0...1_000_000).contains(r.height)
        }
        switch self {
        case .rectangle(let r), .ellipse(let r), .mosaic(let r), .redact(let r), .spotlight(let r): return rect(r)
        case .arrow(let a, let b), .curvedArrow(let a, let b): return point(a) && point(b)
        case .pen(let points), .highlight(let points): return points.count <= AnnotationDraft.maxPenPoints && points.allSatisfy(point)
        case .text(let text, let origin): return text.count <= 32_000 && point(origin)
        case .translatedText(let text, let r): return text.count <= 32_000 && rect(r)
        case .step(let number, let center): return (1...1_000_000).contains(number) && point(center)
        }
    }

    public func offsetBy(dx: Double, dy: Double) -> Self {
        func point(_ p: ShotPoint) -> ShotPoint { ShotPoint(x: p.x + dx, y: p.y + dy) }
        func rect(_ r: ShotRect) -> ShotRect { r.offsetBy(dx: dx, dy: dy) }
        return switch self {
        case .rectangle(let r): .rectangle(rect(r))
        case .ellipse(let r): .ellipse(rect(r))
        case .arrow(let a, let b): .arrow(from: point(a), to: point(b))
        case .curvedArrow(let a, let b): .curvedArrow(from: point(a), to: point(b))
        case .pen(let points): .pen(points.map(point))
        case .highlight(let points): .highlight(points.map(point))
        case .text(let text, let origin): .text(text, origin: point(origin))
        case .step(let number, let center): .step(number: number, center: point(center))
        case .mosaic(let r): .mosaic(rect(r))
        case .redact(let r): .redact(rect(r))
        case .spotlight(let r): .spotlight(rect(r))
        case .translatedText(let text, let r): .translatedText(text, rect: rect(r))
        }
    }

    public var privacyMask: ShotRect? {
        switch self {
        case .redact(let r), .mosaic(let r): r
        default: nil
        }
    }
}
