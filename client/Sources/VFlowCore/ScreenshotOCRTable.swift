import Foundation

public struct ScreenshotOCRTable: Equatable, Sendable {
    public let rows: [[String]]

    public var tsv: String {
        rows.map { $0.map(Self.singleLine).joined(separator: "\t") }.joined(separator: "\n")
    }

    public var markdown: String {
        func line(_ row: [String]) -> String {
            let escaped = row.map { Self.singleLine($0)
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "|", with: "\\|") }
            return "| " + escaped.joined(separator: " | ") + " |"
        }
        // OCR không biết hàng nào là tiêu đề. Dùng tiêu đề trống thay vì biến hàng dữ liệu đầu thành tiêu đề.
        let count = rows[0].count
        return ([line(Array(repeating: "", count: count)), line(Array(repeating: "---", count: count))] + rows.map(line))
            .joined(separator: "\n")
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
    }

    /// Chỉ nhận khi khung chữ lặp lại thành cột. Giữ ô trống thật; không đoán cột cho đoạn văn liền hoặc hàng rời rạc.
    public static func infer(_ boxes: [OCRBox]) -> Self? {
        let rows = OCRText.rows(boxes).map(mergeWords)
        guard rows.count >= 2, let columnCount = rows.map(\.count).max(), (2...32).contains(columnCount) else { return nil }
        for guide in rows.lazy.filter({ $0.count == columnCount }).prefix(8) {
            var samples = Array(repeating: 0, count: columnCount)
            var grid: [[String]] = []
            var completeRows = 0
            for row in rows {
                var cells = Array(repeating: "", count: columnCount)
                var previous = -1
                for box in row {
                    guard let col = guide.indices.dropFirst(previous + 1).min(by: {
                        distance(box, guide[$0]) < distance(box, guide[$1])
                    }), distance(box, guide[col]) <= 0.025 else { break }
                    cells[col] = box.text
                    previous = col
                }
                let present = cells.indices.filter { !cells[$0].isEmpty }
                guard present.count == row.count else { break }
                // Dòng phủ nhiều vùng của cột khác là đoạn văn, dù tình cờ có cùng một mép.
                guard zip(row, present).allSatisfy({ box, col in
                    (col == 0 || box.x >= guide[col - 1].right - 0.02)
                        && (col == columnCount - 1 || box.right <= guide[col + 1].x + 0.02)
                }) else { break }
                for col in present { samples[col] += 1 }
                if present.count == columnCount { completeRows += 1 }
                grid.append(cells)
            }
            if grid.count == rows.count, completeRows >= 2, samples.allSatisfy({ $0 >= 2 }) {
                return Self(rows: grid)
            }
        }
        return nil
    }

    private static func distance(_ a: OCRBox, _ b: OCRBox) -> Double {
        min(abs(a.x - b.x), abs(a.right - b.right), abs(a.x + a.width / 2 - b.x - b.width / 2))
    }

    /// Gộp cụm từ trong cùng một ô; các khoảng trắng lớn bất thường vẫn là ranh giới cột.
    private static func mergeWords(_ row: [OCRBox]) -> [OCRBox] {
        var merged: [OCRBox] = []
        var lastGlyphWidth = 0.0
        for box in row {
            let glyphWidth = box.width / Double(max(1, box.text.count))
            if let i = merged.indices.last, box.x - merged[i].right <= min(0.04, max(0.012, 1.7 * min(glyphWidth, lastGlyphWidth))) {
                let top = max(box.top, merged[i].top), bottom = min(box.y, merged[i].y)
                merged[i].width = max(box.right, merged[i].right) - merged[i].x
                merged[i].y = bottom
                merged[i].height = top - bottom
                merged[i].text += " " + box.text
            } else {
                merged.append(box)
            }
            lastGlyphWidth = glyphWidth
        }
        return merged
    }
}
