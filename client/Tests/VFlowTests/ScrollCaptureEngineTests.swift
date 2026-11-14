import AppKit
import Foundation
import Testing
@testable import VFlow
@testable import VFlowCore

/// Trang giả cao `pageHeight` điểm (nhiễu theo hàng, xen khoảng trắng như dòng chữ) + "cửa sổ" cuộn được. Không chụp
/// màn hình thật, không gửi sự kiện thật — kiểm LOGIC điều phối (chiều cuộn bị đảo, hết trang, header dính, đổi nội dung…).
final class FakeScrollBackend: ScrollCaptureBackend, @unchecked Sendable {
    let page: CGImage
    let frameHeight: Int
    var offset: Int
    /// `true` = cuộn bị đảo (như "cuộn tự nhiên" gửi ngược): `scroll(points: +)` đi LÊN.
    var inverted = false
    /// Khung đầu tiên sau mỗi lần cuộn là khung "đang trượt" (nửa đường) — kiểm vòng đợi nội dung đứng yên.
    var animated = false
    /// Header dính: `n` hàng trên cùng luôn là một dải cố định.
    var stickyHeaderRows = 0
    /// Sau `swapAfter` lần chụp thì đổi sang trang KHÁC hẳn (video/quảng cáo/tải thêm).
    var swapTo: CGImage?
    var swapAfter = Int.max
    private var captures = 0
    private var pendingAnimatedFrame = false
    private var lastOffsetBeforeScroll = 0

    init(page: CGImage, frameHeight: Int, offset: Int = 0) {
        self.page = page
        self.frameHeight = frameHeight
        self.offset = offset
    }

    var maxOffset: Int { page.height - frameHeight }

    func scroll(points: Int) async {
        lastOffsetBeforeScroll = offset
        let delta = inverted ? -points : points
        offset = min(max(offset + delta, 0), maxOffset)
        pendingAnimatedFrame = animated && offset != lastOffsetBeforeScroll
    }

    func captureFrame() async throws -> CGImage {
        captures += 1
        let source = (captures > swapAfter ? swapTo : nil) ?? page
        var y = offset
        if pendingAnimatedFrame { y = (offset + lastOffsetBeforeScroll) / 2; pendingAnimatedFrame = false }
        y = min(y, source.height - frameHeight)
        let crop = source.cropping(to: CGRect(x: 0, y: y, width: source.width, height: frameHeight))!
        guard stickyHeaderRows > 0 else { return crop }
        let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: crop.height - stickyHeaderRows, width: crop.width, height: stickyHeaderRows))
        return ctx.makeImage()!
    }

    /// Trang nhiễu có cấu trúc dòng: 10 hàng chữ (mỗi hàng một mẫu nhiễu riêng) rồi 6 hàng trắng.
    static func makePage(height: Int, width: Int = 120, seed: UInt64 = 7) -> CGImage {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        var state = seed
        for row in 0..<height where row % 16 < 10 {
            for x in 0..<width {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let v = UInt8(truncatingIfNeeded: state >> 33)
                let i = (row * width + x) * 4
                data[i] = v; data[i + 1] = v &* 3; data[i + 2] = v &* 5; data[i + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(data) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

@MainActor
@Suite struct ScrollCaptureEngineTests {
    let frameH = 300
    func engine(_ b: FakeScrollBackend) -> ScrollCaptureEngine {
        ScrollCaptureEngine(backend: b, stepPoints: 210, settleInterval: .milliseconds(1), settleMaxPolls: 6)
    }

    @Test func stitchesAWholePageSeamlesslyUntilTheEnd() async throws {
        let page = FakeScrollBackend.makePage(height: 1500)
        let r = try await engine(FakeScrollBackend(page: page, frameHeight: frameH)).run()
        #expect(r.stop == .reachedEnd)
        #expect(!r.flippedDirection)
        #expect(r.image.height == 1500)
        #expect(RowSignature.make(r.image) == RowSignature.make(page))
    }

    @Test func waitsForSmoothScrollingToSettle() async throws {
        let page = FakeScrollBackend.makePage(height: 1200)
        let b = FakeScrollBackend(page: page, frameHeight: frameH)
        b.animated = true
        let r = try await engine(b).run()
        #expect(RowSignature.make(r.image) == RowSignature.make(page))
    }

    @Test func reversedWheelDirectionAtTopIsAutoCorrected() async throws {
        let page = FakeScrollBackend.makePage(height: 1500)
        let b = FakeScrollBackend(page: page, frameHeight: frameH)
        b.inverted = true // ở đầu trang: cuộn "xuống" thật ra đi lên ⇒ khung giống hệt ⇒ thử chiều ngược
        let r = try await engine(b).run()
        #expect(r.flippedDirection)
        #expect(RowSignature.make(r.image) == RowSignature.make(page))
    }

    @Test func reversedWheelDirectionMidPageIsAutoCorrectedWithoutLosingContent() async throws {
        let page = FakeScrollBackend.makePage(height: 1500)
        let b = FakeScrollBackend(page: page, frameHeight: frameH, offset: 500)
        b.inverted = true // đang ở giữa trang: nội dung dịch NGƯỢC ⇒ đảo chiều và bù 2 bước
        let r = try await engine(b).run()
        #expect(r.flippedDirection)
        let tail = page.cropping(to: CGRect(x: 0, y: 500, width: page.width, height: 1000))!
        #expect(RowSignature.make(r.image) == RowSignature.make(tail))
    }

    @Test func regionThatCannotScrollFailsCleanly() async throws {
        let page = FakeScrollBackend.makePage(height: 300)
        let r = try await engine(FakeScrollBackend(page: page, frameHeight: frameH)).run()
        #expect(r.stop == .notScrollable)
        #expect(r.frameCount == 1)
    }

    @Test func stickyHeaderIsNotRepeatedInTheStitchedImage() async throws {
        let page = FakeScrollBackend.makePage(height: 1500)
        let b = FakeScrollBackend(page: page, frameHeight: frameH)
        b.stickyHeaderRows = 30
        let r = try await engine(b).run()
        #expect(r.stop == .reachedEnd)
        #expect(r.image.height == 1500)
        // Phần dưới header (từ hàng 30) khớp trang gốc ⇒ không có header lặp ở các mối nối.
        let got = RowSignature.make(r.image), want = RowSignature.make(page)
        #expect(Array(got[30...]) == Array(want[30...]))
    }

    @Test func contentSwappingMidwayStopsAndKeepsWhatWasStitched() async throws {
        let page = FakeScrollBackend.makePage(height: 1500)
        let b = FakeScrollBackend(page: page, frameHeight: frameH)
        b.swapTo = FakeScrollBackend.makePage(height: 1500, seed: 999)
        b.swapAfter = 3
        let r = try await engine(b).run()
        #expect(r.stop == .lostAlignment)
        #expect(r.frameCount >= 1 && r.image.height >= frameH)
    }

    @Test func cancelKeepsThePartialResult() async throws {
        let page = FakeScrollBackend.makePage(height: 3000)
        let e = engine(FakeScrollBackend(page: page, frameHeight: frameH))
        var calls = 0
        e.isCancelled = { calls += 1; return calls > 2 }
        let r = try await e.run()
        #expect(r.stop == .cancelled)
        #expect(r.frameCount == 3)
        #expect(r.image.height == frameH + 2 * 210)
    }

    @Test func endlessFeedIsCappedByFrameCount() async throws {
        let page = FakeScrollBackend.makePage(height: 40_000)
        let r = try await engine(FakeScrollBackend(page: page, frameHeight: frameH)).run()
        #expect(r.stop == .maxFrames || r.stop == .maxHeight)
        #expect(r.image.height <= ScrollCapturePolicy.maxHeightPixels + frameH)
    }
}
