import Foundation
import Testing
@testable import VFlowCore

// Mở micro không được chặn luồng chính: kết quả mở có hạn chót, kết quả trễ/của lượt cũ bị bỏ.

@Suite struct MicLaunchTrackerTests {
    @Test func finishBeforeExpireWins() {
        var t = MicLaunchTracker()
        let k = t.begin()
        let r1 = t.finish(k)
        #expect(r1)
        let r2 = t.expire(k)
        #expect(!r2) // hết hạn đến sau kết quả: không còn gì để hết hạn
        #expect(!t.isPending)
    }

    @Test func expiredLaunchIsDroppedAndLateResultLoses() {
        var t = MicLaunchTracker()
        let k = t.begin()
        let r3 = t.expire(k)
        #expect(r3)
        let r4 = t.finish(k)
        #expect(!r4) // engine kẹt thoát muộn: bị bỏ
    }

    @Test func lateResultOfOldGenerationNeverOverwritesNewerLaunch() {
        var t = MicLaunchTracker()
        let old = t.begin()
        let r5 = t.expire(old)
        #expect(r5)
        let fresh = t.begin()
        let r6 = t.finish(old)
        #expect(!r6) // kết quả trễ của lượt cũ
        let r7 = t.expire(old)
        #expect(!r7)
        #expect(t.isPending)    // lượt mới vẫn đang chờ, không bị đụng
        let r8 = t.finish(fresh)
        #expect(r8)
    }

    @Test func supersededLaunchLoses() {
        var t = MicLaunchTracker()
        let a = t.begin()
        let b = t.begin()
        let r9 = t.finish(a)
        #expect(!r9)
        let r10 = t.finish(b)
        #expect(r10)
    }

    @Test func invalidateCancelsPendingOnly() {
        var t = MicLaunchTracker()
        let k = t.begin()
        let r11 = t.invalidate()
        #expect(r11)
        let r12 = t.finish(k)
        #expect(!r12)
        let r13 = t.invalidate()
        #expect(!r13)
    }

    @Test func settlesExactlyOnce() {
        var t = MicLaunchTracker()
        let k = t.begin()
        let r14 = t.finish(k)
        #expect(r14)
        let r15 = t.finish(k)
        #expect(!r15)
    }
}

/// Cổng chặn một hàng đợi nền cho tới khi test thả.
private final class Latch: @unchecked Sendable {
    private let sem = DispatchSemaphore(value: 0)
    func wait() { sem.wait() }
    func release() { sem.signal() }
}

@MainActor
@Suite struct MicLaunchRunnerTests {
    /// Cho các test không kiểm việc hết hạn: luồng chính có thể bận nhiều giây khi cả bộ chạy song song.
    private let farDeadline: TimeInterval = 120

    private func untilPending<T>(_ r: MicLaunchRunner<T>) async {
        while !r.isPending { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func fastWorkReturnsValue() async {
        let r = MicLaunchRunner<Int>(deadline: farDeadline)
        let out = await r.run(on: DispatchQueue(label: "t.fast")) { 42 }
        guard case .value(42) = out else { Issue.record("mong .value(42), được \(out)"); return }
        #expect(!r.isPending)
    }

    @Test func stuckWorkTimesOutAndRunsAbandonHook() async {
        let r = MicLaunchRunner<Int>(deadline: 0.2)
        let latch = Latch()
        var abandoned = false
        let out = await r.run(on: DispatchQueue(label: "t.stuck"), work: { latch.wait(); return 1 },
                              onTimeout: { abandoned = true })
        defer { latch.release() }
        guard case .timedOut = out else { Issue.record("mong .timedOut, được \(out)"); return }
        #expect(abandoned)
    }

    @Test func lateResultOfExpiredLaunchDoesNotOverwriteNextLaunch() async {
        let r = MicLaunchRunner<String>(deadline: 0.2)
        let latch = Latch()
        let stuckQueue = DispatchQueue(label: "t.old")
        let first = await r.run(on: stuckQueue, work: { latch.wait(); return "cũ" })
        guard case .timedOut = first else { Issue.record("lượt 1 phải hết hạn"); return }
        r.deadline = farDeadline

        // Lượt 2 trên hàng đợi khác (engine mới); trong lúc nó chờ, lượt 1 thoát kẹt và trả kết quả trễ.
        let gate = Latch()
        let second = Task { @MainActor in
            await r.run(on: DispatchQueue(label: "t.new"), work: { gate.wait(); return "mới" })
        }
        await untilPending(r)
        latch.release() // kết quả trễ "cũ" về trong lúc lượt 2 đang chờ
        try? await Task.sleep(for: .milliseconds(50))
        #expect(r.isPending) // lượt 2 không bị lượt 1 giải quyết hộ
        gate.release()
        let out = await second.value
        guard case .value("mới") = out else { Issue.record("lượt 2 phải ra \"mới\", được \(out)"); return }
    }

    @Test func cancelResolvesPendingRunAndDropsItsResult() async {
        let r = MicLaunchRunner<Int>(deadline: farDeadline)
        let latch = Latch()
        let task = Task { @MainActor in
            await r.run(on: DispatchQueue(label: "t.cancel"), work: { latch.wait(); return 7 })
        }
        await untilPending(r)
        r.cancel()
        let out = await task.value
        guard case .cancelled = out else { Issue.record("mong .cancelled, được \(out)"); return }
        latch.release()
        try? await Task.sleep(for: .milliseconds(50)) // kết quả trễ không gây trả lần hai (checked continuation sẽ sập nếu có)
        #expect(!r.isPending)
    }

    @Test func newRunCancelsPreviousPendingRun() async {
        let r = MicLaunchRunner<Int>(deadline: farDeadline)
        let latch = Latch()
        let a = Task { @MainActor in
            await r.run(on: DispatchQueue(label: "t.a"), work: { latch.wait(); return 1 })
        }
        await untilPending(r)
        let b = await r.run(on: DispatchQueue(label: "t.b")) { 2 }
        guard case .value(2) = b else { Issue.record("lượt b phải ra 2"); return }
        guard case .cancelled = await a.value else { Issue.record("lượt a phải bị huỷ"); return }
        latch.release()
    }
}
