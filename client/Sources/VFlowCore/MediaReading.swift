import Dispatch

/// Nơi chạy mọi vòng lặp `AVAssetReader`. `copyNextSampleBuffer` chặn luồng gọi cho tới khi CoreMedia giải
/// mã xong; vài lượt cùng lúc trên bể luồng async (rộng bằng số nhân) là đủ để cả app kẹt vĩnh viễn.
@globalActor
public actor MediaReading {
    public static let shared = MediaReading()
    private nonisolated let queue = DispatchSerialQueue(label: "org.aios.vflow.media.reading", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}
