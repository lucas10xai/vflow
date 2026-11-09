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

    @Test func listeningPillIsIconPlusMeterAndSingleLineIsAFullCapsule() {
        let m = IslandLayout.metrics(notch: notch, label: nil, preview: nil, showsMeter: true, maxWidth: 460)
        #expect(m.width == 2 * IslandLayout.horizontalPadding + IslandLayout.iconSize + IslandLayout.itemSpacing + IslandLayout.meterWidth)
        #expect(m.height == IslandLayout.pillHeight)
        #expect(m.cornerRadius == IslandLayout.pillHeight / 2, "một dòng ⇒ tròn đầu")
        #expect(m.hasLabel == false)
    }

    @Test func pillFloatsBelowTheNotchAndCollapsesIntoIt() {
        let m = IslandLayout.metrics(notch: notch, label: nil, preview: nil, showsMeter: true, maxWidth: 460)
        #expect(m.topOffset == 38 + IslandLayout.topGap, "lơ lửng dưới đáy notch")
        #expect(m.collapsedTopOffset + IslandLayout.collapsedHeight == 38, "thu lại nằm gọn trong notch")
    }

    @Test func iconOnlyPillNeverShrinksBelowMinWidth() {
        let m = IslandLayout.metrics(notch: notch, label: nil, preview: nil, showsMeter: false, maxWidth: 460)
        #expect(m.width == IslandLayout.minWidth)
    }

    @Test func labelWidensThePillAndMultiLineLabelBecomesARoundedBlock() {
        let one = IslandLayout.metrics(notch: notch, label: .init(width: 120, height: 17), preview: nil, showsMeter: true, maxWidth: 460)
        let two = IslandLayout.metrics(notch: notch, label: .init(width: 120, height: 34), preview: nil, showsMeter: true, maxWidth: 460)
        #expect(one.width == 2 * IslandLayout.horizontalPadding + IslandLayout.iconSize + IslandLayout.itemSpacing + 120
                + IslandLayout.itemSpacing + IslandLayout.meterWidth)
        #expect(one.height == IslandLayout.pillHeight && one.cornerRadius == IslandLayout.pillHeight / 2)
        #expect(two.height == 34 + 2 * IslandLayout.verticalPadding)
        #expect(two.cornerRadius == IslandLayout.maxCornerRadius, "nhiều dòng ⇒ khối bo góc, không tròn đầu")
    }

    @Test func previewGoesBelowTheRowAndCanWidenThePill() {
        let base = IslandLayout.metrics(notch: notch, label: nil, preview: nil, showsMeter: true, maxWidth: 460)
        let m = IslandLayout.metrics(notch: notch, label: nil, preview: .init(width: 300, height: 30), showsMeter: true, maxWidth: 460)
        #expect(m.height == IslandLayout.iconSize + IslandLayout.bodySpacing + 30 + 2 * IslandLayout.verticalPadding)
        #expect(m.height > base.height)
        #expect(m.width == 300 + 2 * IslandLayout.horizontalPadding)
        #expect(m.cornerRadius == IslandLayout.maxCornerRadius)
    }

    @Test func widthIsCappedAtMaxWidthButNeverBelowTheRow() {
        let capped = IslandLayout.metrics(notch: notch, label: nil, preview: .init(width: 900, height: 30), showsMeter: true, maxWidth: 460)
        #expect(capped.width == 460)
        let row = IslandLayout.metrics(notch: notch, label: nil, preview: nil, showsMeter: true, maxWidth: 460).width
        let tiny = IslandLayout.metrics(notch: notch, label: nil, preview: .init(width: 900, height: 30), showsMeter: true, maxWidth: 10)
        #expect(tiny.width == row, "trần quá nhỏ không được ép viên hẹp hơn hàng gọn")
    }

    @Test func labelMaxWidthLeavesRoomForIconAndMeter() {
        let with = IslandLayout.labelMaxWidth(showsMeter: true, maxWidth: 460)
        let without = IslandLayout.labelMaxWidth(showsMeter: false, maxWidth: 460)
        #expect(without - with == IslandLayout.itemSpacing + IslandLayout.meterWidth)
        #expect(IslandLayout.labelMaxWidth(showsMeter: true, maxWidth: 10) == 0)
    }

    @Test func machineWithoutNotchHangsAtTopGapUnderTheMenuBar() {
        let m = IslandLayout.metrics(notch: nil, label: nil, preview: nil, showsMeter: true, maxWidth: 460)
        #expect(m.topOffset == IslandLayout.topGap)
    }

    @Test func canvasAlwaysFitsTheTallestPossiblePillForEverySizeWithAndWithoutNotch() {
        for n in [notch, nil] {
            for s in OverlaySize.allCases {
                let label = IslandLayout.Body(width: IslandLayout.labelMaxWidth(showsMeter: true, maxWidth: s.maxContainerWidth),
                                              height: 2 * IslandLayout.textLineHeight)
                let preview = IslandLayout.Body(width: s.maxPreviewWidth,
                                                height: Double(s.livePreviewLineCount) * IslandLayout.previewLineHeight)
                let m = IslandLayout.metrics(notch: n, label: label, preview: s.livePreviewLineCount > 0 ? preview : nil,
                                             showsMeter: true, maxWidth: s.maxContainerWidth)
                let c = IslandLayout.canvasSize(notch: n, maxWidth: s.maxContainerWidth, previewLines: s.livePreviewLineCount)
                #expect(c.width >= m.width + 2 * IslandLayout.shadowMargin - 0.001, "cỡ \(s)")
                #expect(c.height >= m.topOffset + m.height + IslandLayout.shadowMargin - 0.001, "cỡ \(s)")
            }
        }
    }
    // MARK: nhãn thân

    @Test func plainListeningProcessingAndDoneHaveNoBodySoTheShapeDoesNotPulsePerDictation() {
        #expect(OverlayText.islandBody(.listening(level: 0)) == nil)
        #expect(OverlayText.islandBody(.transcribing) == nil)
        #expect(OverlayText.islandBody(.done) == nil)
    }

    @Test func modesNoticesAndErrorsCarryTheirTextInTheBody() {
        #expect(OverlayText.islandBody(.listeningLocked(level: 0)) == OverlayText.present(.listeningLocked(level: 0)).text)
        #expect(OverlayText.islandBody(.listeningCommand(level: 0)) != nil)
        #expect(OverlayText.islandBody(.listeningTranslate(target: "Tiếng Anh", level: 0)) == "Dịch → Tiếng Anh")
        #expect(OverlayText.islandBody(.notice("Đã huỷ")) == "Đã huỷ")
        #expect(OverlayText.islandBody(.error("x"))?.hasPrefix("Lỗi:") == true)
    }
}
