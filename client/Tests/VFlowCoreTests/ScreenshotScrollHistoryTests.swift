import Foundation
import Testing
@testable import VFlowCore

/// Trang giả: dòng chữ (chữ ký riêng) xen kẽ khoảng trắng (chữ ký 0), cuộn bằng cách cắt cửa sổ.
fileprivate struct FakePage {
    var rows: [UInt64]

    init(lines: Int, seed: UInt64 = 1) {
        var out: [UInt64] = []
        var state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        for _ in 0..<lines {
            for _ in 0..<10 {      // 10 hàng chữ, mỗi hàng chữ ký khác nhau
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                out.append(state | 1)
            }
            out.append(contentsOf: [UInt64](repeating: 0, count: 6)) // khoảng trắng giữa các dòng
        }
        rows = out
    }

    func window(top: Int, height: Int) -> [UInt64] { Array(rows[top..<(top + height)]) }
}

@Suite struct ScrollStitchTests {
    fileprivate let page = FakePage(lines: 60)

    @Test func identicalFrames() {
        let f = page.window(top: 0, height: 240)
        #expect(ScrollStitch.compare(previous: f, next: f) == .identical)
    }

    @Test func scrollingDownIsDetectedWithExactShift() {
        let a = page.window(top: 0, height: 240), b = page.window(top: 170, height: 240)
        #expect(ScrollStitch.compare(previous: a, next: b) == .scrolledDown(170))
    }

    @Test func scrollingUpIsDetectedAsReversedDirection() {
        let a = page.window(top: 170, height: 240), b = page.window(top: 0, height: 240)
        #expect(ScrollStitch.compare(previous: a, next: b) == .scrolledUp(170))
    }

    @Test func stickyHeaderDoesNotBreakTheMatch() {
        var a = page.window(top: 100, height: 240), b = page.window(top: 270, height: 240)
        for i in 0..<14 { a[i] = 0xABCD_0000 + UInt64(i); b[i] = 0xABCD_0000 + UInt64(i) } // header cố định 14 hàng
        #expect(ScrollStitch.compare(previous: a, next: b) == .scrolledDown(170))
    }

    @Test func tallStickyHeaderAndFooterStillMatch() {
        var a = page.window(top: 100, height: 400), b = page.window(top: 380, height: 400)   // chồng lấn 120 hàng
        for i in 0..<40 { a[i] = 0xABCD_0000 + UInt64(i); b[i] = 0xABCD_0000 + UInt64(i) }          // header 40 hàng
        for i in 380..<400 { a[i] = 0xDCBA_0000 + UInt64(i); b[i] = 0xDCBA_0000 + UInt64(i) }      // footer 20 hàng
        #expect(ScrollStitch.compare(previous: a, next: b) == .scrolledDown(280))
    }

    @Test func unrelatedPagesAreNotStitched() {
        let other = FakePage(lines: 60, seed: 99)
        let a = page.window(top: 0, height: 240), b = other.window(top: 0, height: 240)
        #expect(ScrollStitch.compare(previous: a, next: b) == .unrelated)
    }

    @Test func tooLittleInformationIsRejectedInsteadOfGuessing() {
        // Gần như toàn nền trắng, chỉ 5 hàng chữ dịch chỗ: không đủ tin cậy ⇒ không đoán độ dịch.
        var a = [UInt64](repeating: 0, count: 240), b = a
        for i in 0..<5 { a[100 + i] = UInt64(1000 + i); b[60 + i] = UInt64(1000 + i) }
        #expect(ScrollStitch.compare(previous: a, next: b) == .unrelated)
    }

    @Test func frameTooShortIsUnrelated() {
        let f = [UInt64](repeating: 1, count: 10)
        #expect(ScrollStitch.compare(previous: f, next: f) == .unrelated)
    }

    @Test func totalHeightAddsShifts() {
        #expect(ScrollStitch.totalHeight(frameHeight: 800, shifts: [560, 560, 100]) == 2020)
    }

    @Test func stepKeepsAnOverlap() {
        #expect(ScrollCapturePolicy.stepPoints(forSelectionHeight: 1000) == 700)
        #expect(ScrollCapturePolicy.stepPoints(forSelectionHeight: 20) == 40)
    }
}

@Suite struct ScreenshotHistoryTests {
    func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("vflow-shot-test-\(UUID().uuidString)", isDirectory: true)
    }

    func perms(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1
    }

    @Test func addCreatesPrivateDirectoryAndFile() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScreenshotHistoryStore(directory: dir)
        let url = try store.add(png: Data(repeating: 7, count: 100))
        #expect(perms(dir) == 0o700)
        #expect(perms(url) == 0o600)
        #expect(store.list().count == 1)
        #expect(store.totalBytes() == 100)
    }

    @Test func listIsNewestFirst() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScreenshotHistoryStore(directory: dir)
        let now = Date()
        try store.add(png: Data(count: 1), at: now.addingTimeInterval(-100))
        try store.add(png: Data(count: 2), at: now)
        #expect(store.list().map(\.entry.bytes) == [2, 1])
    }

    @Test func pruneDropsExpiredAndKeepsFresh() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScreenshotHistoryStore(directory: dir)
        let now = Date()
        let policy = ScreenshotHistoryPolicy(maxAgeDays: 7, maxMegabytes: 500)
        try store.add(png: Data(count: 10), at: now.addingTimeInterval(-10 * 86_400), policy: .init(maxAgeDays: 365, maxMegabytes: 500))
        try store.add(png: Data(count: 20), at: now, policy: .init(maxAgeDays: 365, maxMegabytes: 500))
        #expect(store.prune(policy: policy, now: now) == 1)
        #expect(store.list().map(\.entry.bytes) == [20])
    }

    @Test func pruneBySizeDropsOldestButNeverTheNewest() {
        let policy = ScreenshotHistoryPolicy(maxAgeDays: 30, maxMegabytes: 10)
        let now = Date()
        let mb = 1_048_576
        let entries = [
            ScreenshotHistoryEntry(name: "new", date: now, bytes: 12 * mb),               // một mình đã vượt trần
            ScreenshotHistoryEntry(name: "mid", date: now.addingTimeInterval(-60), bytes: 3 * mb),
            ScreenshotHistoryEntry(name: "old", date: now.addingTimeInterval(-120), bytes: 3 * mb),
        ]
        let drop = Set(policy.prune(entries: entries, now: now))
        #expect(drop == ["mid", "old"])
    }

    @Test func policyClampsCorruptSettings() {
        let p = ScreenshotHistoryPolicy(maxAgeDays: 0, maxMegabytes: 99_999)
        #expect(p.maxAgeDays == 1 && p.maxMegabytes == 5000)
        let q = ScreenshotHistoryPolicy(maxAgeDays: -5, maxMegabytes: -1)
        #expect(q.maxAgeDays == 1 && q.maxMegabytes == 10)
    }

    @Test func removeAllEmptiesTheFolder() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ScreenshotHistoryStore(directory: dir)
        try store.add(png: Data(count: 5))
        try store.add(png: Data(count: 5), at: Date().addingTimeInterval(-5))
        #expect(store.removeAll() == 2)
        #expect(store.list().isEmpty)
    }

    @Test func listOnMissingDirectoryIsEmpty() {
        #expect(ScreenshotHistoryStore(directory: tempDir()).list().isEmpty)
    }
}

@Suite struct PinZoomTests {
    @Test func scrollingUpZoomsInAndDownZoomsOut() {
        #expect(PinZoom.scale(current: 1, deltaY: 10, originalWidth: 400, originalHeight: 300) > 1)
        #expect(PinZoom.scale(current: 1, deltaY: -10, originalWidth: 400, originalHeight: 300) < 1)
    }

    @Test func scaleIsClamped() {
        #expect(PinZoom.scale(current: 7.9, deltaY: 500, originalWidth: 400, originalHeight: 300) == PinZoom.maxScale)
        // ảnh nhỏ: không thu tới mức cạnh ngắn < minSide
        let s = PinZoom.scale(current: 0.2, deltaY: -500, originalWidth: 100, originalHeight: 100)
        #expect(100 * s >= PinZoom.minSide - 0.0001)
    }

    @Test func resizeKeepsTheCenter() {
        let f = ShotRect(minX: 100, minY: 100, width: 200, height: 100)
        let r = PinZoom.resized(frame: f, originalWidth: 200, originalHeight: 100, scale: 2)
        #expect(r.midX == f.midX && r.midY == f.midY && r.width == 400 && r.height == 200)
    }
}
