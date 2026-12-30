import Foundation

/// Vị trí theo tỉ lệ 0…1, gốc trên-trái.
public struct StudioPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// Một đoạn trên dòng thời gian. Mọi mốc là giây của BẢN QUAY GỐC, nên cắt hay đổi tốc độ đoạn phim thì zoom, che, chữ vẫn
/// dính đúng cảnh của nó.
public protocol StudioSegment: Identifiable, Equatable, Sendable {
    var id: UUID { get }
    var start: Double { get set }
    var end: Double { get set }
}

public struct StudioClip: StudioSegment, Codable {
    public static let speeds = [0.5, 1, 1.5, 2, 4, 8]
    public var id = UUID()
    public var start: Double
    public var end: Double
    public var speed = 1.0
    public init(start: Double, end: Double, speed: Double = 1) { self.start = start; self.end = end; self.speed = speed }
    public var duration: Double { (end - start) / speed }
}

public struct StudioZoom: StudioSegment, Codable {
    public static let amounts = 1.1...4.0
    public var id = UUID()
    public var start: Double
    public var end: Double
    public var amount = 1.8
    /// Điểm nhìn cố định; `nil` là tự đi theo con trỏ.
    public var focus: StudioPoint?
    public init(start: Double, end: Double, amount: Double = 1.8, focus: StudioPoint? = nil) {
        self.start = start; self.end = end; self.amount = amount; self.focus = focus
    }

    /// Mỗi cụm cú bấm gần nhau thành một lần zoom. Bỏ cú bấm cuối cùng ở cuối bản quay: đó là lúc bấm Dừng.
    public static func automatic(clicks: [Double], duration: Double) -> [StudioZoom] {
        var zooms: [StudioZoom] = []
        for click in clicks.sorted() where click < duration - 0.8 {
            let start = max(0, click - 0.5), end = min(duration, click + 1.8)
            if let last = zooms.last, start - last.end < 1.5 { zooms[zooms.count - 1].end = max(last.end, end) }
            else { zooms.append(StudioZoom(start: start, end: end)) }
        }
        return zooms
    }
}

/// Bố cục khác thường trong một đoạn; ngoài các đoạn này là màn hình kèm webcam ở góc.
public struct StudioScene: StudioSegment, Codable {
    public enum Layout: String, Codable, CaseIterable, Sendable {
        case cameraOnly, screenOnly, split
        public var title: String {
            switch self {
            case .cameraOnly: "Chỉ webcam"
            case .screenOnly: "Ẩn webcam"
            case .split: "Chia đôi"
            }
        }
    }
    public var id = UUID()
    public var start: Double
    public var end: Double
    public var layout: Layout
    public init(start: Double, end: Double, layout: Layout = .cameraOnly) { self.start = start; self.end = end; self.layout = layout }
}

public struct StudioMask: StudioSegment, Codable {
    public enum Style: String, Codable, CaseIterable, Sendable {
        case blur, pixelate, highlight
        public var title: String {
            switch self {
            case .blur: "Làm mờ"
            case .pixelate: "Ô vuông"
            case .highlight: "Làm nổi"
            }
        }
    }
    public var id = UUID()
    public var start: Double
    public var end: Double
    public var style: Style
    /// Góc trên-trái và cỡ, theo tỉ lệ màn hình đã quay.
    public var origin: StudioPoint
    public var size: StudioPoint
    public init(start: Double, end: Double, style: Style = .blur, origin: StudioPoint = .init(x: 0.35, y: 0.4), size: StudioPoint = .init(x: 0.3, y: 0.2)) {
        self.start = start; self.end = end; self.style = style; self.origin = origin; self.size = size
    }
}

public struct StudioText: StudioSegment, Codable {
    public var id = UUID()
    public var start: Double
    public var end: Double
    public var text: String
    public var center: StudioPoint
    /// Cỡ chữ theo chiều cao khung.
    public var size: Double
    public init(start: Double, end: Double, text: String = "Chữ mới", center: StudioPoint = .init(x: 0.5, y: 0.12), size: Double = 0.06) {
        self.start = start; self.end = end; self.text = text; self.center = center; self.size = size
    }
}

/// Phần "trông thế nào", dùng lại được cho bản quay khác.
public struct StudioStyle: Codable, Equatable, Sendable {
    public enum Aspect: String, Codable, CaseIterable, Sendable {
        case original, wide, vertical, square, classic, tall
        public var title: String {
            switch self {
            case .original: "Theo màn hình"
            case .wide: "16:9"
            case .vertical: "9:16"
            case .square: "1:1"
            case .classic: "4:3"
            case .tall: "3:4"
            }
        }
        var ratio: Double? {
            switch self {
            case .original: nil
            case .wide: 16.0 / 9
            case .vertical: 9.0 / 16
            case .square: 1
            case .classic: 4.0 / 3
            case .tall: 3.0 / 4
            }
        }
    }

    public enum Background: Codable, Equatable, Hashable, Sendable {
        case preset(ScreenshotBackdrop.Fill)
        /// RRGGBB.
        case color(String)
        /// Tên tệp trong thư mục nền dùng chung.
        case image(String)
    }

    public enum Smoothing: String, Codable, CaseIterable, Sendable {
        case none, light, strong
        public var title: String {
            switch self {
            case .none: "Giữ nguyên"
            case .light: "Vừa"
            case .strong: "Mượt"
            }
        }
        /// Độ rộng làm mượt, giây.
        var width: Double { self == .none ? 0 : self == .light ? 0.05 : 0.11 }
    }

    public enum CameraShape: String, Codable, CaseIterable, Sendable {
        case circle, rounded, square
        public var title: String { self == .circle ? "Tròn" : self == .rounded ? "Bo góc" : "Vuông" }
    }

    public var aspect = Aspect.original
    public var background = Background.preset(.dusk)
    /// Lề quanh màn hình, theo cạnh ngắn của khung.
    public var padding = 0.06
    public var corner = 0.02
    public var shadow = 0.6

    public var showsCursor = true
    public var cursorSize = 1.6
    public var smoothing = Smoothing.strong
    public var hidesIdleCursor = false
    public var showsClicks = true
    public var showsKeys = true

    public var showsCamera = true
    public var cameraShape = CameraShape.circle
    public var cameraCenter = StudioPoint(x: 0.88, y: 0.82)
    /// Theo cạnh ngắn của khung.
    public var cameraSize = 0.28
    public var mirrorsCamera = true
    public var blursCameraBackground = false
    public var shrinksCameraOnZoom = true

    public var showsCaptions = true
    public var captionScale = 1.0
    public var captionsOnTop = false

    public init() {}
}

public struct StudioProject: Codable, Equatable, Sendable {
    public var name: String
    public var createdAt: Date
    /// Cỡ hình gốc, điểm ảnh.
    public var width: Int
    public var height: Int
    public var duration: Double
    public var hasCamera: Bool
    /// Track tiếng trong tệp hình: micro (nếu có) đứng trước tiếng máy.
    public var hasMicrophone: Bool
    public var hasSystemAudio: Bool

    public var clips: [StudioClip]
    public var zooms: [StudioZoom] = []
    public var scenes: [StudioScene] = []
    public var masks: [StudioMask] = []
    public var texts: [StudioText] = []
    public var cues: [TranscriptCue] = []
    public var style: StudioStyle
    public var microphoneVolume = 1.0
    public var systemVolume = 1.0
    /// Tên tệp nhạc trong thư mục dự án.
    public var music: String?
    public var musicVolume = 0.2

    public init(name: String, createdAt: Date, width: Int, height: Int, duration: Double, hasCamera: Bool = false,
                hasMicrophone: Bool = false, hasSystemAudio: Bool = false, style: StudioStyle = .init()) {
        self.name = name; self.createdAt = createdAt; self.width = width; self.height = height; self.duration = duration
        self.hasCamera = hasCamera; self.hasMicrophone = hasMicrophone; self.hasSystemAudio = hasSystemAudio
        self.style = style
        clips = [StudioClip(start: 0, end: duration)]
    }

    public var timeline: StudioTimeline { StudioTimeline(clips) }

    /// Cỡ khung xuất; `shortEdge` là cạnh ngắn (1080 cho 1080p). Không phóng to quá hai lần hình gốc.
    public func canvasSize(shortEdge: Int) -> CGSize {
        let ratio = style.aspect.ratio ?? Double(width) / Double(max(1, height))
        let short = Double(shortEdge)
        func even(_ value: Double) -> Double { max(2, (value / 2).rounded() * 2) }
        return ratio >= 1 ? CGSize(width: even(short * ratio), height: even(short)) : CGSize(width: even(short), height: even(short / ratio))
    }

    // MARK: Sửa phim

    public static let shortestClip = 0.1

    /// Cắt đôi đoạn phim ở mốc `time` của bản dựng. Trả `false` khi quá sát mép.
    @discardableResult public mutating func split(at time: Double) -> Bool {
        guard let (index, source) = timeline.locate(time) else { return false }
        let clip = clips[index]
        guard source - clip.start >= Self.shortestClip, clip.end - source >= Self.shortestClip else { return false }
        clips[index].end = source
        clips.insert(StudioClip(start: source, end: clip.end, speed: clip.speed), at: index + 1)
        return true
    }

    /// Bỏ khoảng `start…end` của bản gốc khỏi phim. Không bao giờ bỏ hết phim.
    @discardableResult public mutating func cut(from start: Double, to end: Double) -> Bool {
        let kept = clips.flatMap { clip -> [StudioClip] in
            guard end > clip.start, start < clip.end else { return [clip] }
            var parts: [StudioClip] = []
            if start - clip.start >= Self.shortestClip {
                var left = clip
                left.end = start
                parts.append(left)
            }
            if clip.end - end >= Self.shortestClip { parts.append(StudioClip(start: end, end: clip.end, speed: clip.speed)) }
            return parts
        }
        guard !kept.isEmpty, kept != clips else { return false }
        clips = kept
        return true
    }

    @discardableResult public mutating func removeClip(_ id: UUID) -> Bool {
        guard clips.count > 1, let index = clips.firstIndex(where: { $0.id == id }) else { return false }
        clips.remove(at: index)
        return true
    }
}

/// Đổi qua lại giữa giờ của bản dựng và giờ của bản quay gốc.
public struct StudioTimeline: Equatable, Sendable {
    public let clips: [StudioClip]
    private let starts: [Double]
    public let duration: Double

    public init(_ clips: [StudioClip]) {
        self.clips = clips
        var total = 0.0
        starts = clips.map { clip in defer { total += clip.duration }; return total }
        duration = total
    }

    /// Đoạn phim và mốc gốc ứng với `time` của bản dựng.
    public func locate(_ time: Double) -> (index: Int, source: Double)? {
        guard let index = starts.lastIndex(where: { $0 <= max(0, time) }) else { return nil }
        let clip = clips[index]
        return (index, min(clip.end, clip.start + (max(0, time) - starts[index]) * clip.speed))
    }

    /// Các khoảng của bản dựng đang chiếu phần `start…end` của bản gốc. Rỗng nếu phần đó đã bị cắt.
    public func ranges(from start: Double, to end: Double) -> [ClosedRange<Double>] {
        clips.indices.compactMap { index in
            let clip = clips[index], from = max(start, clip.start), to = min(end, clip.end)
            guard to > from else { return nil }
            return starts[index] + (from - clip.start) / clip.speed ... starts[index] + (to - clip.start) / clip.speed
        }
    }

    /// Mốc của bản dựng khi bắt đầu đoạn thứ `index`.
    public func start(of index: Int) -> Double { starts[index] }
}

// MARK: - Dữ liệu ghi kèm

/// Con trỏ, cú bấm và phím tắt trong lúc quay; vị trí theo tỉ lệ vùng quay, giờ theo bản quay.
public struct StudioInput: Codable, Equatable, Sendable {
    public struct Move: Codable, Equatable, Sendable {
        public var time: Double, x: Double, y: Double
        public init(time: Double, x: Double, y: Double) { self.time = time; self.x = x; self.y = y }
        /// Mảng ba số thay vì ba khoá: một giờ quay có hơn 200 nghìn điểm.
        public init(from decoder: any Decoder) throws {
            var values = try decoder.unkeyedContainer()
            time = try values.decode(Double.self)
            x = try values.decode(Double.self)
            y = try values.decode(Double.self)
        }
        public func encode(to encoder: any Encoder) throws {
            var values = encoder.unkeyedContainer()
            for value in [time, x, y] { try values.encode((value * 10_000).rounded() / 10_000) }
        }
    }
    public struct Key: Codable, Equatable, Sendable {
        public var time: Double, label: String
        public init(time: Double, label: String) { self.time = time; self.label = label }
    }
    public struct Shape: Codable, Equatable, Sendable {
        public var time: Double, cursor: Int
        public init(time: Double, cursor: Int) { self.time = time; self.cursor = cursor }
    }
    /// Hình con trỏ lưu ở `con-tro-<thứ tự>.png`; cỡ và điểm bấm theo điểm logic.
    public struct Cursor: Codable, Equatable, Sendable {
        public var width: Double, height: Double, hotX: Double, hotY: Double
        public init(width: Double, height: Double, hotX: Double, hotY: Double) { self.width = width; self.height = height; self.hotX = hotX; self.hotY = hotY }
    }

    /// Bề rộng vùng quay theo điểm logic, để vẽ con trỏ đúng cỡ.
    public var pointWidth: Double
    public var moves: [Move] = []
    public var clicks: [Move] = []
    public var keys: [Key] = []
    public var shapes: [Shape] = []
    public var cursors: [Cursor] = []

    public init(pointWidth: Double) { self.pointWidth = pointWidth }

    /// Nhãn của một lần bấm phím, hoặc `nil` nếu không được ghi. Chỉ phím tắt và phím điều khiển: gõ chữ thường có thể là
    /// mật khẩu nên không bao giờ lưu.
    public static func keyLabel(characters: String?, keyCode: UInt16, command: Bool, control: Bool, option: Bool, shift: Bool) -> String? {
        let special: [UInt16: String] = [36: "↩", 48: "⇥", 53: "esc", 49: "Space", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑", 116: "⇞", 121: "⇟", 115: "↖", 119: "↘"]
        let key = special[keyCode] ?? characters?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        guard !key.isEmpty, command || control || [36, 48, 53].contains(keyCode) else { return nil }
        return (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + key
    }

    /// Phần tử cuối cùng có giờ không quá `time`; mảng đã xếp theo giờ.
    static func last<T>(in items: [T], at time: Double, _ key: (T) -> Double) -> Int? {
        var low = 0, high = items.count
        while low < high {
            let middle = (low + high) / 2
            if key(items[middle]) <= time { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }

    public func cursor(at time: Double) -> Int? { Self.last(in: shapes, at: time, \.time).map { shapes[$0].cursor } ?? (cursors.isEmpty ? nil : 0) }

    /// Phím đang hiện và nó đã hiện bao lâu.
    public func key(at time: Double, lasting: Double = 1.3) -> (label: String, age: Double)? {
        guard let index = Self.last(in: keys, at: time, \.time), time - keys[index].time < lasting else { return nil }
        return (keys[index].label, time - keys[index].time)
    }

    public func click(at time: Double, lasting: Double = 0.45) -> (click: Move, age: Double)? {
        guard let index = Self.last(in: clicks, at: time, \.time), time - clicks[index].time < lasting else { return nil }
        return (clicks[index], time - clicks[index].time)
    }
}

/// Đường đi của con trỏ và của khung nhìn, tính sẵn ở 60 mốc mỗi giây cho cả bản quay. Làm mượt nhìn cả trước lẫn sau, nên
/// con trỏ không bị trễ so với cú bấm và zoom vào xong đúng lúc bấm.
public struct StudioMotion: Sendable {
    public static let rate = 60.0
    private let x: [Double], y: [Double], shown: [Double]
    private let zoom: [Double], focusX: [Double], focusY: [Double]

    public init(input: StudioInput?, zooms: [StudioZoom], style: StudioStyle, duration: Double) {
        let count = max(1, Int((duration * Self.rate).rounded(.up)) + 1)
        var rawX = [Double](repeating: 0.5, count: count), rawY = rawX, active = [Double](repeating: 0, count: count)
        if let moves = input?.moves, let first = moves.first {
            var next = 0, current = first, movedAt = -Double.infinity
            for index in 0..<count {
                let time = Double(index) / Self.rate
                while next < moves.count, moves[next].time <= time {
                    if hypot(moves[next].x - current.x, moves[next].y - current.y) > 0.001 { movedAt = moves[next].time }
                    current = moves[next]
                    next += 1
                }
                (rawX[index], rawY[index]) = (current.x, current.y)
                active[index] = time - movedAt < 1.5 ? 1 : 0
            }
            if style.hidesIdleCursor {
                for click in input?.clicks ?? [] {
                    for index in max(0, Int(click.time * Self.rate))..<min(count, Int((click.time + 1.5) * Self.rate)) where index < count { active[index] = 1 }
                }
            } else { active = [Double](repeating: 1, count: count) }
        }
        x = Self.smooth(rawX, width: style.smoothing.width)
        y = Self.smooth(rawY, width: style.smoothing.width)
        shown = style.hidesIdleCursor ? Self.smooth(active, width: 0.08) : active

        // Khung nhìn theo con trỏ phải lười hơn con trỏ nhiều, không thì cả màn hình lắc theo tay.
        let calmX = Self.smooth(rawX, width: 0.45), calmY = Self.smooth(rawY, width: 0.45)
        var amount = [Double](repeating: 0, count: count), fx = [Double?](repeating: nil, count: count), fy = fx
        for item in zooms {
            for index in max(0, Int(item.start * Self.rate))..<max(0, min(count, Int(item.end * Self.rate))) where index < count {
                amount[index] = log(item.amount) // zoom đều tay theo cấp số nhân, không giật lúc đầu
                fx[index] = item.focus?.x ?? calmX[index]
                fy[index] = item.focus?.y ?? calmY[index]
            }
        }
        zoom = Self.smooth(amount, width: 0.2).map(exp)
        focusX = Self.smooth(Self.fillGaps(fx), width: 0.2)
        focusY = Self.smooth(Self.fillGaps(fy), width: 0.2)
    }

    /// Ngoài các đoạn zoom, giữ điểm nhìn của lần zoom gần nhất: thu ra đúng chỗ đã phóng vào.
    private static func fillGaps(_ values: [Double?]) -> [Double] {
        var before = [Int?](repeating: nil, count: values.count), after = before, seen: Int?
        for index in values.indices { if values[index] != nil { seen = index }; before[index] = seen }
        seen = nil
        for index in values.indices.reversed() { if values[index] != nil { seen = index }; after[index] = seen }
        return values.indices.map { index in
            switch (before[index], after[index]) {
            case (let left?, let right?): values[index - left <= right - index ? left : right] ?? 0.5
            case (let only?, nil), (nil, let only?): values[only] ?? 0.5
            case (nil, nil): 0.5
            }
        }
    }

    /// Ba lượt trung bình trượt, gần như đường cong chuông có độ lệch `width` giây.
    static func smooth(_ values: [Double], width: Double) -> [Double] {
        let radius = Int((width * rate).rounded())
        guard radius > 0, values.count > 1 else { return values }
        var current = values
        for _ in 0..<3 {
            var sums = [0.0]
            sums.reserveCapacity(current.count + 1)
            for value in current { sums.append(sums[sums.count - 1] + value) }
            let last = current.count - 1
            // Ngoài hai đầu coi như giá trị đầu/cuối kéo dài, để không bị hút về 0.
            current = current.indices.map { index in
                let low = index - radius, high = index + radius
                var sum = sums[min(last, high) + 1] - sums[max(0, low)]
                if low < 0 { sum += Double(-low) * current[0] }
                if high > last { sum += Double(high - last) * current[last] }
                return sum / Double(2 * radius + 1)
            }
        }
        return current
    }

    private func value(_ values: [Double], _ time: Double) -> Double {
        let position = min(max(0, time * Self.rate), Double(values.count - 1)), index = Int(position)
        guard index + 1 < values.count else { return values[index] }
        return values[index] + (values[index + 1] - values[index]) * (position - Double(index))
    }

    public func cursor(at time: Double) -> (position: StudioPoint, opacity: Double) {
        (StudioPoint(x: value(x, time), y: value(y, time)), value(shown, time))
    }

    public func viewport(at time: Double) -> (scale: Double, focus: StudioPoint) {
        (max(1, value(zoom, time)), StudioPoint(x: value(focusX, time), y: value(focusY, time)))
    }
}

/// Khung chữ nhật của màn hình trong khung hình, gốc dưới-trái như Core Image.
public enum StudioLayout {
    /// Đặt hình vừa khít trong `area`.
    public static func fit(width: Double, height: Double, in area: CGRect) -> CGRect {
        let scale = min(area.width / max(1, width), area.height / max(1, height))
        let size = CGSize(width: width * scale, height: height * scale)
        return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Phóng cả thẻ màn hình quanh điểm nhìn; thẻ phóng to luôn phủ kín chỗ cũ, không hở nền ở mép.
    public static func zoomed(_ card: CGRect, scale: Double, focus: StudioPoint, canvas: CGSize) -> CGRect {
        guard scale > 1.0001 else { return card }
        let width = card.width * scale, height = card.height * scale
        let x = min(max(canvas.width / 2 - focus.x * width, card.maxX - width), card.minX)
        let y = min(max(canvas.height / 2 - (1 - focus.y) * height, card.maxY - height), card.minY)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
