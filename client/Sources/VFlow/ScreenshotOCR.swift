import CoreGraphics
import Foundation
import Vision
import VFlowCore

/// Đọc chữ trong ảnh chụp bằng Vision — CHẠY HOÀN TOÀN TRÊN MÁY (không mạng, không gửi ảnh đi đâu).
/// Kết quả chỉ gồm giá trị thuần (`Sendable`) để chuyển giữa luồng nền và luồng chính.
enum ScreenshotOCR {
    struct MaskHit: Sendable {
        /// Chuẩn hoá 0…1, gốc dưới-trái, trong ảnh đã cắt (xem `OCRBox`).
        var x: Double, y: Double, width: Double, height: Double
        var kind: SensitiveKind
    }

    struct Result: Sendable {
        var boxes: [OCRBox]
        var masks: [MaskHit]
        var tableWords: [OCRBox]
        var text: String { OCRText.join(boxes) }
    }

    enum Failure: Error, LocalizedError {
        case vision(String)
        var errorDescription: String? {
            switch self { case .vision(let m): "Không đọc được chữ (\(m))" }
        }
    }

    /// Ngôn ngữ ưu tiên: tiếng Việt rồi tiếng Anh, chỉ những cái bản Vision này thật sự hỗ trợ.
    /// [INFERENCE] `vi-VT` có trong danh sách của macOS 13+; chưa đo độ chính xác dấu trên chữ thật.
    static func preferredLanguages(supported: [String]) -> [String] {
        ["vi-VT", "en-US"].filter(supported.contains)
    }

    private static let queue = DispatchQueue(label: "org.aios.vflow.screenshot.vision", qos: .userInitiated)

    /// `perform` của Vision chặn luồng gọi trong khi chính nó cần bể luồng async để chạy tiếp. Gọi từ một
    /// `Task` thì máy ít nhân có thể kẹt vĩnh viễn, nên luôn chạy trên hàng đợi riêng.
    private static func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Swift.Result(catching: work)) }
        }
    }

    /// Nhận dạng chữ; `detectSensitive` thì tìm thêm thông tin nhạy cảm và trả khung từng chỗ. Chạy ở luồng nền.
    static func analyze(_ image: CGImage, detectSensitive: Bool, forTable: Bool = false) async throws -> Result {
        try await onQueue { try analyzeSync(image, detectSensitive: detectSensitive, forTable: forTable) }
    }

    struct CodeResult: Sendable {
        var payloads: [String]
        var unreadable: Int
    }

    static func codes(_ image: CGImage) async throws -> CodeResult {
        try await onQueue {
            let request = VNDetectBarcodesRequest()
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            var result = CodeResult(payloads: [], unreadable: 0)
            var seen: Set<String> = []
            for observation in request.results ?? [] {
                if let payload = observation.payloadStringValue, !payload.isEmpty {
                    if seen.insert(payload).inserted { result.payloads.append(payload) }
                } else {
                    result.unreadable += 1
                }
            }
            return result
        }
    }

    private static func analyzeSync(_ image: CGImage, detectSensitive: Bool, forTable: Bool) throws -> Result {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let languages = preferredLanguages(supported: supported)
        if languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = languages
        }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw Failure.vision(error.localizedDescription)
        }
        var boxes: [OCRBox] = []
        var masks: [MaskHit] = []
        var tableWords: [OCRBox] = []
        let wordPattern = forTable ? try NSRegularExpression(pattern: #"\S+"#) : nil
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let b = observation.boundingBox
            let value = candidate.string
            let box = OCRBox(text: value, x: b.minX, y: b.minY, width: b.width, height: b.height)
            boxes.append(box)
            if let wordPattern {
                let words = wordPattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap { match -> OCRBox? in
                    guard let range = Range(match.range, in: value),
                          let r = try? candidate.boundingBox(for: range)?.boundingBox else { return nil }
                    return OCRBox(text: String(value[range]), x: r.minX, y: r.minY, width: r.width, height: r.height)
                }
                // Vision có thể chỉ trả khung cả dòng cho mọi từ: không được giả rằng đã tách cột.
                let distinct = zip(words, words.dropFirst()).allSatisfy { first, next in abs(first.x - next.x) > 0.0001 }
                tableWords.append(contentsOf: !words.isEmpty && distinct ? words : [box])
            }
            guard detectSensitive else { continue }
            for m in SensitiveDetector.matches(in: candidate.string) {
                // Khung CHÍNH XÁC của đoạn khớp (không phải cả dòng) để chỉ che đúng chỗ cần che.
                guard let rect = try? candidate.boundingBox(for: m.range)?.boundingBox else { continue }
                masks.append(MaskHit(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height, kind: m.kind))
            }
        }
        return Result(boxes: boxes, masks: masks, tableWords: tableWords)
    }
}
