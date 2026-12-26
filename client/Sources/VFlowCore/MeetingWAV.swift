import Darwin
import Foundation

public enum MeetingTimeline {
    public struct Placement: Equatable, Sendable {
        public let silenceFrames: Int
        public let skipFrames: Int
    }

    public static let sampleRate = 16_000

    /// Cùng mốc host monotonic cho hai đường. Đệm khi đến muộn, cắt phần trùng khi một buffer
    /// đến sớm; dung sai nhỏ giữa các buffer tránh chèn/cắt theo độ tròn của bộ resample.
    public static func place(timestamp: Double, epoch: Double, written: Int, incoming: Int) -> Placement? {
        let frames = (timestamp - epoch) * Double(sampleRate)
        guard frames.isFinite, abs(frames) < Double(Int32.max) else { return nil }
        let delta = Int(frames.rounded()) - written
        if written > 0 && abs(delta) <= 32 { return Placement(silenceFrames: 0, skipFrames: 0) }
        return Placement(silenceFrames: max(0, delta), skipFrames: min(incoming, max(0, -delta)))
    }
}

public enum MeetingWAVError: LocalizedError, Sendable {
    case storage(operation: String, code: Int32), tooLong, missingTimestamp, overrun

    public var errorDescription: String? {
        switch self {
        case let .storage(operation, code): "Không thể \(operation): \(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)"
        case .tooLong: "Bản ghi đạt giới hạn tệp WAV 4 GB."
        case .missingTimestamp: "Không nhận được mốc thời gian âm thanh hợp lệ."
        case .overrun: "Ổ đĩa không theo kịp luồng âm thanh."
        }
    }
}

/// Ghi tiến, dành riêng quyền ghi cho một hàng đợi. Sau mỗi lần ghi, công bố kích thước
/// RIFF + data trong một pwrite header. Nếu app chết giữa payload và header, WAV chuẩn
/// vẫn đọc được tiền tố đã công bố (không coi phần đuôi chưa xác nhận là mẫu hợp lệ).
public final class MeetingWAVWriter {
    public static let headerSize = 44
    public static let maxDataBytes = Int(UInt32.max - 37)
    private var fd: Int32
    public private(set) var sampleFrames = 0

    public init(url: URL) throws {
        let opened = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) } ?? -1
        }
        guard opened >= 0 else { throw MeetingWAVError.storage(operation: "tạo tệp WAV", code: errno) }
        fd = opened
        do { try write(Self.header(dataBytes: 0), at: 0, operation: "ghi header WAV") }
        catch {
            _ = Darwin.close(fd)
            fd = -1
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    deinit { if fd >= 0 { _ = Darwin.close(fd) } }

    public func append(_ pcm: Data, droppingFrames: Int = 0, silenceFrames: Int = 0) throws {
        precondition(pcm.count.isMultiple(of: 2) && (0...pcm.count / 2).contains(droppingFrames) && silenceFrames >= 0)
        let stored = sampleFrames * 2
        let available = Self.maxDataBytes - stored
        let payload = pcm.dropFirst(droppingFrames * 2)
        guard payload.count <= available, silenceFrames <= (available - payload.count) / 2 else { throw MeetingWAVError.tooLong }
        let silenceBytes = silenceFrames * 2
        guard silenceBytes + payload.count > 0 else { return }
        var position = Self.headerSize + stored
        if silenceBytes > 0 {
            let zero = Data(count: min(silenceBytes, MeetingTimeline.sampleRate * 2))
            while position < Self.headerSize + stored + silenceBytes {
                let count = min(zero.count, Self.headerSize + stored + silenceBytes - position)
                try write(zero.prefix(count), at: position, operation: "đệm đồng bộ WAV")
                position += count
            }
        }
        if !payload.isEmpty { try write(payload, at: position, operation: "ghi mẫu WAV") }
        let total = stored + silenceBytes + payload.count
        try write(Self.header(dataBytes: total), at: 0, operation: "cập nhật header WAV")
        sampleFrames = total / 2
    }

    public func close() throws {
        guard fd >= 0 else { return }
        let result = Darwin.close(fd)
        fd = -1
        guard result == 0 else { throw MeetingWAVError.storage(operation: "đóng tệp WAV", code: errno) }
    }

    private func write(_ bytes: Data, at position: Int, operation: String) throws {
        try bytes.withUnsafeBytes { data in
            guard let address = data.baseAddress else { return }
            var written = 0
            while written < data.count {
                let count = Darwin.pwrite(fd, address.advanced(by: written), data.count - written, off_t(position + written))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw MeetingWAVError.storage(operation: operation, code: count == 0 ? EIO : errno) }
                written += count
            }
        }
    }

    private static func header(dataBytes: Int) -> Data {
        var data = Data()
        data.reserveCapacity(headerSize)
        func add<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8); add(UInt32(36 + dataBytes))
        data.append(contentsOf: "WAVEfmt ".utf8); add(UInt32(16))
        add(UInt16(1)); add(UInt16(1)); add(UInt32(MeetingTimeline.sampleRate))
        add(UInt32(MeetingTimeline.sampleRate * 2)); add(UInt16(2)); add(UInt16(16))
        data.append(contentsOf: "data".utf8); add(UInt32(dataBytes))
        return data
    }
}
