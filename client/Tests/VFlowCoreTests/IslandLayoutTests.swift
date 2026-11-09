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

    @Test func rowOnlyIslandIsNotchPlusTwoWingsAndFlareAndStartsCollapsedAtTheNotch() {
        let m = IslandLayout.metrics(notch: notch, body: nil, maxWidth: 460)
        #expect(m.width == 200 + 2 * IslandLayout.wingWidth + 2 * IslandLayout.flare)
        #expect(m.height == 38)
        #expect(m.hasBody == false)
        #expect(m.collapsedWidth == 200 && m.collapsedHeight == 38, "thu lại phải chìm đúng vào notch phần cứng")
    }

    @Test func bodyAddsHeightAndWidensOnlyWhenWiderThanTheRow() {
        let narrow = IslandLayout.metrics(notch: notch, body: .init(width: 80, height: 17), maxWidth: 460)
        let row = IslandLayout.metrics(notch: notch, body: nil, maxWidth: 460)
        #expect(narrow.width == row.width, "thân hẹp không làm hình rộng ra")
        #expect(narrow.height == 38 + 17 + IslandLayout.bodyTopPadding + IslandLayout.bodyBottomPadding)
        #expect(narrow.bottomRadius > row.bottomRadius)
        let wide = IslandLayout.metrics(notch: notch, body: .init(width: 400, height: 17), maxWidth: 460)
        #expect(wide.width == 400 + 2 * IslandLayout.bodyHorizontalPadding + 2 * IslandLayout.flare)
    }

    @Test func widthIsCappedAtMaxWidthButNeverBelowTheRow() {
        let capped = IslandLayout.metrics(notch: notch, body: .init(width: 900, height: 17), maxWidth: 460)
        #expect(capped.width == 460)
        let rowWidth = IslandLayout.metrics(notch: notch, body: nil, maxWidth: 460).width
        let tiny = IslandLayout.metrics(notch: notch, body: .init(width: 900, height: 17), maxWidth: 100)
        #expect(tiny.width == rowWidth, "trần quá nhỏ không được ép hàng notch hẹp hơn các cánh")
    }

    @Test func machineWithoutNotchUsesFallbackRowAndGrowsFromNothing() {
        let m = IslandLayout.metrics(notch: nil, body: nil, maxWidth: 460)
        #expect(m.rowHeight == IslandLayout.fallbackRowHeight)
        #expect(m.gap == IslandLayout.fallbackGap)
        #expect(m.collapsedHeight == 0)
    }

    @Test func canvasAlwaysFitsTheTallestPossibleIslandForEverySize() {
        for s in OverlaySize.allCases {
            let body = IslandLayout.Body(width: s.maxPreviewWidth,
                                         height: IslandLayout.maxBodyHeight(previewLines: s.livePreviewLineCount))
            let m = IslandLayout.metrics(notch: notch, body: body, maxWidth: s.maxContainerWidth)
            let c = IslandLayout.canvasSize(rowHeight: m.rowHeight, maxWidth: s.maxContainerWidth, previewLines: s.livePreviewLineCount)
            #expect(c.width >= m.width + 2 * IslandLayout.shadowMargin - 0.001, "cỡ \(s)")
            #expect(c.height >= m.height + IslandLayout.shadowMargin - 0.001, "cỡ \(s)")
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
