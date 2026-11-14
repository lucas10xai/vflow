import Foundation
import Testing
@testable import VFlowCore

@Suite struct MagnifierTests {
    let bounds = ShotRect(minX: 0, minY: 0, width: 1000, height: 600)
    func p(_ x: Double, _ y: Double) -> ShotPoint { ShotPoint(x: x, y: y) }

    @Test func magnifierSitsBelowRightOfTheCursorByDefault() {
        let r = MagnifierLayout.rect(cursor: p(200, 100), bounds: bounds)
        #expect(r.minX == 200 + MagnifierLayout.offset && r.minY == 100 + MagnifierLayout.offset)
        #expect(r.width == MagnifierLayout.size && r.height == MagnifierLayout.totalHeight)
    }

    @Test func magnifierFlipsLeftAndUpNearTheEdgesAndNeverLeavesTheScreen() {
        let right = MagnifierLayout.rect(cursor: p(990, 100), bounds: bounds)
        #expect(right.maxX <= 990 - MagnifierLayout.offset + 0.001, "lật sang trái con trỏ")
        let bottom = MagnifierLayout.rect(cursor: p(200, 590), bounds: bounds)
        #expect(bottom.maxY <= 590 - MagnifierLayout.offset + 0.001, "lật lên trên con trỏ")
        for c in [p(0, 0), p(1000, 600), p(1000, 0), p(0, 600), p(500, 300)] {
            let r = MagnifierLayout.rect(cursor: c, bounds: bounds)
            #expect(r.minX >= 0 && r.minY >= 0 && r.maxX <= 1000 && r.maxY <= 600, "\(c)")
        }
    }

    @Test func samplingWindowIsAlwaysAFullGridAndShiftsInsteadOfShrinkingAtTheEdges() throws {
        let mid = try #require(MagnifierSampling.window(centerPixelX: 100, centerPixelY: 80, imageWidth: 400, imageHeight: 300))
        #expect(mid.rect == PixelRect(x: 93, y: 73, width: 15, height: 15) && mid.centerColumn == 7 && mid.centerRow == 7)
        let corner = try #require(MagnifierSampling.window(centerPixelX: 1, centerPixelY: 0, imageWidth: 400, imageHeight: 300))
        #expect(corner.rect == PixelRect(x: 0, y: 0, width: 15, height: 15))
        #expect(corner.centerColumn == 1 && corner.centerRow == 0, "pixel dưới con trỏ vẫn đúng chỗ khi lưới bị dịch")
        let far = try #require(MagnifierSampling.window(centerPixelX: 399, centerPixelY: 299, imageWidth: 400, imageHeight: 300))
        #expect(far.rect == PixelRect(x: 385, y: 285, width: 15, height: 15) && far.centerColumn == 14 && far.centerRow == 14)
    }

    @Test func samplingRejectsPointsOutsideOrImagesSmallerThanTheGrid() {
        #expect(MagnifierSampling.window(centerPixelX: -1, centerPixelY: 5, imageWidth: 400, imageHeight: 300) == nil)
        #expect(MagnifierSampling.window(centerPixelX: 400, centerPixelY: 5, imageWidth: 400, imageHeight: 300) == nil)
        #expect(MagnifierSampling.window(centerPixelX: 3, centerPixelY: 3, imageWidth: 10, imageHeight: 300) == nil)
    }

    @Test func hexIsUppercaseWithLeadingZeros() {
        #expect(ColorHex.format(r: 255, g: 59, b: 48) == "#FF3B30")
        #expect(ColorHex.format(r: 0, g: 5, b: 10) == "#00050A")
    }
}

@Suite struct OCRTextTests {
    func box(_ t: String, _ x: Double, _ y: Double, _ w: Double = 0.2, _ h: Double = 0.05) -> OCRBox {
        OCRBox(text: t, x: x, y: y, width: w, height: h)
    }

    @Test func readsTopToBottomThenLeftToRightRegardlessOfInputOrder() {
        let boxes = [box("Dòng hai", 0.10, 0.60), box("thế giới", 0.35, 0.801), box("Xin chào", 0.10, 0.80)]
        let expected = "Xin chào  thế giới\nDòng hai"
        #expect(OCRText.join(boxes) == expected)
        #expect(OCRText.join(boxes.reversed()) == expected)
        #expect(OCRText.join(boxes.shuffled()) == expected)
    }

    @Test func closeBlocksOnTheSameRowAreSeparatedByOneSpaceAndFarOnesByTwo() {
        let near = OCRText.join([box("a", 0.10, 0.5, 0.1), box("b", 0.21, 0.5, 0.1)]) // khe 0.01
        #expect(near == "a b")
        let far = OCRText.join([box("a", 0.10, 0.5, 0.1), box("b", 0.60, 0.5, 0.1)])
        #expect(far == "a  b")
    }

    @Test func blocksThatBarelyOverlapVerticallyAreSeparateLines() {
        // Chồng lấn 0,01 trên chiều cao 0,05 = 20% < 50% ⇒ hai dòng.
        #expect(OCRText.join([box("trên", 0.1, 0.55), box("dưới", 0.1, 0.51)]) == "trên\ndưới")
    }

    @Test func blankBlocksAreDroppedAndEmptyInputGivesEmptyText() {
        #expect(OCRText.join([]) == "")
        #expect(OCRText.join([box("  ", 0.1, 0.5), box("\n", 0.2, 0.5)]) == "")
        #expect(OCRText.join([box("x", 0.1, 0.5), box(" ", 0.3, 0.5)]) == "x")
        #expect(OCRText.lineCount("") == 0 && OCRText.lineCount("a") == 1 && OCRText.lineCount("a\nb\nc") == 3)
    }

    @Test func visionCoordinatesMapToTopLeftScreenPoints() {
        // Vùng cắt 400×200 điểm đặt ở (100, 50) trên màn hình. Khối ở 1/4 ngang, giữa-dưới theo Vision (gốc dưới-trái).
        let r = OCRGeometry.toScreen(x: 0.25, y: 0.5, width: 0.5, height: 0.25, crop: ShotRect(minX: 100, minY: 50, width: 400, height: 200))
        #expect(r == ShotRect(minX: 200, minY: 100, width: 200, height: 50))
        // Khối sát ĐÁY ảnh theo Vision (y = 0) phải nằm sát đáy vùng cắt trên màn hình.
        let bottom = OCRGeometry.toScreen(x: 0, y: 0, width: 1, height: 0.1, crop: ShotRect(minX: 0, minY: 0, width: 100, height: 100))
        #expect(bottom.maxY == 100 && bottom.minY == 90)
    }

    @Test func paddingGrowsTheMaskAndIsClampedToTheSelection() {
        let sel = ShotRect(minX: 0, minY: 0, width: 100, height: 100)
        #expect(OCRGeometry.padded(ShotRect(minX: 10, minY: 10, width: 20, height: 10), by: 2, within: sel) == ShotRect(minX: 8, minY: 8, width: 24, height: 14))
        #expect(OCRGeometry.padded(ShotRect(minX: 0, minY: 0, width: 20, height: 10), by: 3, within: sel) == ShotRect(minX: 0, minY: 0, width: 23, height: 13))
        #expect(OCRGeometry.padded(ShotRect(minX: 500, minY: 500, width: 5, height: 5), by: 2, within: sel) == nil)
    }

    @Test func appKitAndLocalCoordinatesRoundTripOnAnOffsetDisplay() {
        let display = ShotRect(minX: -249, minY: 1329, width: 2560, height: 1440) // màn hình phụ nằm TRÊN màn hình chính
        let local = ShotRect(minX: 100, minY: 200, width: 300, height: 150)
        let appKit = ScreenshotSpace.appKitRect(forLocal: local, displayFrame: display)
        #expect(appKit == ShotRect(minX: -149, minY: 1329 + 1440 - 350, width: 300, height: 150))
        #expect(ScreenshotSpace.localRect(forAppKit: appKit, displayFrame: display) == local)
        // Sát mép trên màn hình (local.minY = 0) phải ra sát mép trên khung AppKit.
        let top = ScreenshotSpace.appKitRect(forLocal: ShotRect(minX: 0, minY: 0, width: 10, height: 10), displayFrame: display)
        #expect(top.maxY == display.maxY)
    }
}

@Suite struct SensitiveDetectorTests {
    func found(_ s: String) -> [(String, SensitiveKind)] {
        SensitiveDetector.matches(in: s).map { (String(s[$0.range]), $0.kind) }
    }

    @Test func findsEmailAndVietnamesePhoneNumbers() {
        let r = found("Liên hệ: nghia.le+vflow@example.com hoặc 0912 345 678")
        #expect(r.count == 2)
        #expect(r[0] == ("nghia.le+vflow@example.com", .email))
        #expect(r[1] == ("0912 345 678", .phone))
        #expect(found("Gọi +84 912 345 678 nhé").first?.1 == .phone)
        #expect(found("hotline 0912.345.678").first?.1 == .phone)
    }

    @Test func longDigitRunsAreAccountsOrCardsNotPhones() {
        #expect(found("STK 0123 4567 8901").map(\.1) == [.longNumber])
        #expect(found("Số thẻ: 4111 1111 1111 1111").first?.0 == "4111 1111 1111 1111")
        #expect(found("CCCD 079203001234").first?.1 == .longNumber)
        #expect(found("Mã đơn 123456789").first?.1 == .longNumber, "9 chữ số trở lên")
    }

    @Test func passwordRuleMasksOnlyTheValueAndKeepsTheLabel() {
        #expect(found("Mật khẩu: hunter2-secret").first! == ("hunter2-secret", .password))
        #expect(found("password=abc12345").first! == ("abc12345", .password))
        #expect(found("MK 8899xyz").first?.0 == "8899xyz")
        #expect(found("Tài khoản: admin   Mật khẩu: Zx9!q7").map(\.0) == ["Zx9!q7"])
    }

    @Test func passwordRuleDoesNotFireOnWordsThatMerelyContainTheKeyword() {
        #expect(found("mkdir backup").isEmpty)
        #expect(found("passport của anh").isEmpty)
        #expect(found("bypass the proxy").isEmpty)
    }

    @Test func otpAndSecretsAreRecognized() {
        #expect(found("Mã OTP: 482913").first! == ("482913", .otp))
        #expect(found("mã xác nhận 7731").first?.1 == .otp)
        #expect(found("key sk-abcdefghijklmnopqrstuvwx").first?.1 == .secret)
        #expect(found("token ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123").first?.1 == .secret)
        #expect(found("Bearer eyJhbGciOiJI.eyJzdWIiOiIxMjM0.SflKxwRJSMeKKF2QT4fw").first?.1 == .secret)
        #expect(found("sha 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08").first?.1 == .secret)
    }

    @Test func ordinaryTextAndFormattedNumbersAreLeftAlone() {
        for s in ["Ngày 14/11/2026 lúc 10:30", "Giá 4.250.000.000 đ", "Năm 2026, quý 3", "Tăng 12% so với quý trước.",
                  "Phiên bản 1.2.3", "Xin chào, đây là một câu bình thường."] {
            #expect(found(s).isEmpty, "\(s)")
        }
    }

    @Test func overlappingRulesKeepTheMostSpecificOne() {
        // Giá trị mật khẩu trông như số điện thoại ⇒ vẫn là MỘT khớp, loại mật khẩu (luật cụ thể hơn thắng).
        let r = found("Mật khẩu: 0912345678")
        #expect(r.count == 1 && r[0].1 == .password)
    }

    @Test func matchesComeBackInReadingOrderWithoutOverlap() {
        let s = "a@b.co  0912 345 678  Mật khẩu: abcdef"
        let m = SensitiveDetector.matches(in: s)
        #expect(m.map(\.kind) == [.email, .phone, .password])
        for (a, b) in zip(m, m.dropFirst()) { #expect(a.range.upperBound <= b.range.lowerBound) }
    }
}
