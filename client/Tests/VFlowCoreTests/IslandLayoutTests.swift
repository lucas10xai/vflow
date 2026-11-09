import Testing
@testable import VFlowCore

@Suite struct IslandLayoutTests {
    // MacBook có notch: 2056×1329, notch 200pt cao 38pt, KHÔNG đối xứng tuyệt đối để bắt lỗi dùng midX màn hình.
    let screen = OverlayLayout.Rect(minX: 0, minY: 0, width: 2056, height: 1329)
    let visibleWithMenuBar = OverlayLayout.Rect(minX: 0, minY: 80, width: 2056, height: 1211)
    let leftWidth = 900.0
    let rightWidth = 956.0 // khe notch = [900, 1100], tâm 1000 ≠ midX 1028

    func aux() throws -> (left: OverlayLayout.Rect, right: OverlayLayout.Rect) {
        try #require(OverlayLayout.auxiliaryAreas(screenFrame: screen, leftWidth: leftWidth, rightWidth: rightWidth, height: 38))
    }

    // MARK: vị trí

    @Test func islandTouchesScreenTopAndCentersOnTheNotchGapNotTheScreen() throws {
        let a = try aux()
        let canvas = OverlayLayout.Rect(minX: 0, minY: 0, width: 548, height: 150)
        let r = OverlayLayout.frame(contentSize: canvas, screenFrame: screen, visibleFrame: visibleWithMenuBar,
                                    auxiliaryLeft: a.left, auxiliaryRight: a.right, position: .island, topInset: 38)
        #expect(r.maxY == screen.maxY, "chạm đỉnh màn hình để liền với notch")
        #expect(abs(r.midX - 1000) < 0.001, "tâm theo khe notch, không theo tâm màn hình")
    }

    @Test func islandWithoutNotchHangsUnderTheMenuBarAndTouchesTopWhenMenuBarHidden() {
        let canvas = OverlayLayout.Rect(minX: 0, minY: 0, width: 548, height: 150)
        let menu = OverlayLayout.Rect(minX: 0, minY: 0, width: 1440, height: 875)
        let plain = OverlayLayout.Rect(minX: 0, minY: 0, width: 1440, height: 900)
        let under = OverlayLayout.frame(contentSize: canvas, screenFrame: plain, visibleFrame: menu,
                                        auxiliaryLeft: nil, auxiliaryRight: nil, position: .island)
        #expect(under.maxY == menu.maxY)
        #expect(abs(under.midX - plain.midX) < 0.001)
        let hidden = OverlayLayout.frame(contentSize: canvas, screenFrame: plain, visibleFrame: plain,
                                         auxiliaryLeft: nil, auxiliaryRight: nil, position: .island)
        #expect(hidden.maxY == plain.maxY)
    }

    @Test func islandStaysInsideASecondaryScreenWithNegativeOrigin() {
        let secondary = OverlayLayout.Rect(minX: -249, minY: 1329, width: 2560, height: 1440)
        let canvas = OverlayLayout.Rect(minX: 0, minY: 0, width: 548, height: 150)
        let r = OverlayLayout.frame(contentSize: canvas, screenFrame: secondary, visibleFrame: secondary,
                                    auxiliaryLeft: nil, auxiliaryRight: nil, position: .island)
        #expect(r.minX >= secondary.minX && r.maxX <= secondary.maxX)
        #expect(r.minY >= secondary.minY && r.maxY <= secondary.maxY)
    }

    // MARK: notch

    @Test func notchIsTheGapBetweenAuxiliaryAreasWithSafeAreaHeight() throws {
        let n = try #require(IslandLayout.notch(screenFrame: screen, leftWidth: leftWidth, rightWidth: rightWidth, safeTop: 38))
        #expect(n == .init(width: 200, height: 38))
    }

    @Test func noNotchWhenAnyAuxiliaryAreaOrSafeInsetIsMissing() {
        #expect(IslandLayout.notch(screenFrame: screen, leftWidth: nil, rightWidth: rightWidth, safeTop: 38) == nil)
        #expect(IslandLayout.notch(screenFrame: screen, leftWidth: leftWidth, rightWidth: nil, safeTop: 38) == nil)
        #expect(IslandLayout.notch(screenFrame: screen, leftWidth: leftWidth, rightWidth: rightWidth, safeTop: 0) == nil)
    }

    // MARK: kích thước hình

    let notch = IslandLayout.Notch(width: 200, height: 38)
    let oneLine = IslandLayout.Body(width: 80, height: 17)

    @Test func singleLineLabelIsAFullCapsuleFloatingBelowTheNotch() {
        let m = IslandLayout.metrics(notch: notch, label: oneLine, preview: nil, maxWidth: 460)
        #expect(m.height == IslandLayout.pillHeight)
        #expect(m.cornerRadius == IslandLayout.pillHeight / 2, "một dòng ⇒ tròn đầu")
        #expect(m.width == IslandLayout.minWidth, "nhãn ngắn không làm viên hẹp hơn minWidth")
        #expect(m.topOffset == 38 + IslandLayout.topGap, "lơ lửng dưới đáy notch")
    }

    @Test func collapsedStateTucksIntoTheNotchAndNoNotchHangsAtTopGap() {
        let m = IslandLayout.metrics(notch: notch, label: oneLine, preview: nil, maxWidth: 460)
        #expect(m.collapsedTopOffset + IslandLayout.collapsedHeight == 38, "thu lại nằm gọn trong notch")
        let none = IslandLayout.metrics(notch: nil, label: oneLine, preview: nil, maxWidth: 460)
        #expect(none.topOffset == IslandLayout.topGap)
    }

    @Test func longLabelWidensThePill() {
        let wide = IslandLayout.metrics(notch: notch, label: .init(width: 380, height: 17), preview: nil, maxWidth: 460)
        #expect(wide.width == 380 + 2 * IslandLayout.horizontalPadding)
    }

    @Test func previewAddsHeightWithSpacingAndMakesItARoundedBlock() {
        let withPreview = IslandLayout.metrics(notch: notch, label: oneLine, preview: .init(width: 300, height: 30), maxWidth: 460)
        #expect(withPreview.height == 17 + IslandLayout.bodySpacing + 30 + 2 * IslandLayout.verticalPadding)
        #expect(withPreview.cornerRadius == IslandLayout.maxCornerRadius, "nhiều dòng ⇒ khối bo góc, không tròn đầu")
    }

    @Test func widthIsCappedAtMaxWidthButNeverBelowMinWidth() {
        let capped = IslandLayout.metrics(notch: notch, label: oneLine, preview: .init(width: 900, height: 30), maxWidth: 460)
        #expect(capped.width == 460)
        let tiny = IslandLayout.metrics(notch: notch, label: oneLine, preview: .init(width: 900, height: 30), maxWidth: 10)
        #expect(tiny.width == IslandLayout.minWidth)
    }

    @Test func textMaxWidthLeavesRoomForPadding() {
        #expect(IslandLayout.textMaxWidth(maxWidth: 460) == 460 - 2 * IslandLayout.horizontalPadding)
        #expect(IslandLayout.textMaxWidth(maxWidth: 10) == 0)
    }

    @Test func canvasAlwaysFitsTheTallestPossiblePillForEverySizeWithAndWithoutNotch() {
        for n in [notch, nil] {
            for s in OverlaySize.allCases {
                let lines = s.livePreviewLineCount
                let text = IslandLayout.textMaxWidth(maxWidth: s.maxContainerWidth)
                let m = IslandLayout.metrics(
                    notch: n, label: .init(width: text, height: 2 * IslandLayout.textLineHeight),
                    preview: lines > 0 ? .init(width: text, height: Double(lines) * IslandLayout.previewLineHeight) : nil,
                    maxWidth: s.maxContainerWidth)
                let c = IslandLayout.canvasSize(notch: n, maxWidth: s.maxContainerWidth, previewLines: lines)
                #expect(c.width >= m.width + 2 * IslandLayout.shadowMargin - 0.001, "cỡ \(s)")
                #expect(c.height >= m.topOffset + m.height + IslandLayout.shadowMargin - 0.001, "cỡ \(s)")
            }
        }
    }
}
