import Foundation
import Testing
@testable import VFlowCore

@Suite struct ScreenshotSelectionTests {
    let bounds = ShotRect(minX: 0, minY: 0, width: 1000, height: 600)
    let sel = ShotRect(minX: 200, minY: 100, width: 300, height: 200)

    func p(_ x: Double, _ y: Double) -> ShotPoint { ShotPoint(x: x, y: y) }

    @Test func dragInAnyDirectionGivesTheSameNormalizedRectClampedToTheScreen() {
        let a = ScreenshotSelection.rect(from: p(500, 300), to: p(200, 100), within: bounds)
        let b = ScreenshotSelection.rect(from: p(200, 100), to: p(500, 300), within: bounds)
        #expect(a == b)
        #expect(a == sel)
        let out = ScreenshotSelection.rect(from: p(900, 500), to: p(1200, 900), within: bounds)
        #expect(out == ShotRect(minX: 900, minY: 500, width: 100, height: 100), "kéo ra ngoài màn hình bị kẹp ở mép")
    }

    @Test func shortDragIsAClickSoAWindowCanBePickedInstead() {
        #expect(ScreenshotSelection.isClick(from: p(10, 10), to: p(12, 13)))
        #expect(!ScreenshotSelection.isClick(from: p(10, 10), to: p(10, 20)), "đủ dài theo một trục là kéo thật")
    }

    @Test func hitPrefersCornersOverEdgesThenInsideThenOutside() {
        #expect(ScreenshotSelection.hit(p(200, 100), selection: sel) == .handle(.topLeft))
        #expect(ScreenshotSelection.hit(p(500, 300), selection: sel) == .handle(.bottomRight))
        #expect(ScreenshotSelection.hit(p(350, 100), selection: sel) == .handle(.top))
        #expect(ScreenshotSelection.hit(p(200, 200), selection: sel) == .handle(.left))
        #expect(ScreenshotSelection.hit(p(350, 200), selection: sel) == .inside)
        #expect(ScreenshotSelection.hit(p(50, 50), selection: sel) == .outside)
    }

    @Test func resizingACornerMovesOnlyThatCornerAndKeepsTheOppositeOneFixed() {
        let r = ScreenshotSelection.resize(sel, handle: .bottomRight, to: p(600, 400), within: bounds)
        #expect(r == ShotRect(minX: 200, minY: 100, width: 400, height: 300))
        let t = ScreenshotSelection.resize(sel, handle: .top, to: p(999, 50), within: bounds)
        #expect(t == ShotRect(minX: 200, minY: 50, width: 300, height: 250), "cạnh giữa chỉ đổi một trục, bỏ qua x")
    }

    @Test func draggingAHandlePastTheOppositeEdgeFlipsInsteadOfGoingNegative() {
        let r = ScreenshotSelection.resize(sel, handle: .right, to: p(100, 999), within: bounds)
        #expect(r == ShotRect(minX: 100, minY: 100, width: 100, height: 200), "cạnh trái (x=200) đứng yên, vùng lật sang trái")
    }

    @Test func resizeNeverGoesBelowMinSizeOrOutsideTheScreen() {
        let tiny = ScreenshotSelection.resize(sel, handle: .right, to: p(201, 0), within: bounds)
        #expect(tiny.width == ScreenshotSelection.minSize && tiny.minX == 200)
        let edge = ScreenshotSelection.resize(sel, handle: .bottomRight, to: p(5000, 5000), within: bounds)
        #expect(edge.maxX == bounds.maxX && edge.maxY == bounds.maxY)
        let corner = ShotRect(minX: 990, minY: 590, width: 10, height: 10)
        let squeezed = ScreenshotSelection.resize(corner, handle: .left, to: p(999, 0), within: bounds)
        #expect(squeezed.width >= ScreenshotSelection.minSize && squeezed.maxX <= bounds.maxX && squeezed.minX >= bounds.minX)
    }

    @Test func movingKeepsSizeAndStaysInsideTheScreen() {
        let m = ScreenshotSelection.move(sel, dx: 10, dy: -20, within: bounds)
        #expect(m == ShotRect(minX: 210, minY: 80, width: 300, height: 200))
        let far = ScreenshotSelection.move(sel, dx: 5000, dy: 5000, within: bounds)
        #expect(far.width == 300 && far.height == 200 && far.maxX == 1000 && far.maxY == 600)
        let up = ScreenshotSelection.move(sel, dx: -5000, dy: -5000, within: bounds)
        #expect(up.minX == 0 && up.minY == 0)
    }

    // MARK: thanh công cụ + nhãn

    let tool = (width: 400.0, height: 44.0)

    @Test func toolbarSitsRightAlignedBelowTheSelectionWhenThereIsRoom() {
        let o = ScreenshotSelection.toolbarOrigin(selection: sel, toolbar: tool, within: bounds)
        #expect(o == p(sel.maxX - 400, sel.maxY + 8))
    }

    @Test func toolbarFlipsAboveThenInsideWhenTheScreenEdgeLeavesNoRoom() {
        let low = ShotRect(minX: 200, minY: 400, width: 300, height: 190) // đáy 590, còn 10 pt dưới
        let above = ScreenshotSelection.toolbarOrigin(selection: low, toolbar: tool, within: bounds)
        #expect(above.y == low.minY - 8 - 44)
        let full = ShotRect(minX: 0, minY: 0, width: 1000, height: 600)
        let inside = ScreenshotSelection.toolbarOrigin(selection: full, toolbar: tool, within: bounds)
        #expect(inside.y == full.maxY - 8 - 44, "toàn màn hình: thanh công cụ nằm trong, sát đáy")
        #expect(bounds.contains(inside))
    }

    @Test func toolbarIsClampedHorizontallyEvenForANarrowSelectionNearTheLeftEdge() {
        let narrow = ShotRect(minX: 5, minY: 100, width: 60, height: 60)
        let o = ScreenshotSelection.toolbarOrigin(selection: narrow, toolbar: tool, within: bounds)
        #expect(o.x == 0)
        let right = ShotRect(minX: 950, minY: 100, width: 50, height: 50)
        let r = ScreenshotSelection.toolbarOrigin(selection: right, toolbar: tool, within: bounds)
        #expect(r.x + 400 <= bounds.maxX)
    }

    @Test func sizeLabelGoesAboveTheTopLeftOrInsideWhenAtTheTopEdge() {
        let label = (width: 80.0, height: 22.0)
        let o = ScreenshotSelection.sizeLabelOrigin(selection: sel, label: label, within: bounds)
        #expect(o == p(200, 100 - 6 - 22))
        let top = ShotRect(minX: 300, minY: 0, width: 200, height: 100)
        let inside = ScreenshotSelection.sizeLabelOrigin(selection: top, label: label, within: bounds)
        #expect(inside.y == 6, "sát mép trên: nhãn nằm trong vùng chọn")
    }
}

@Suite struct WindowPickerTests {
    func w(_ id: Int, _ x: Double, _ y: Double, _ w: Double, _ h: Double, layer: Int = 0, alpha: Double = 1, pid: Int = 100) -> WindowInfo {
        WindowInfo(id: id, ownerPID: pid, layer: layer, alpha: alpha, frame: ShotRect(minX: x, minY: y, width: w, height: h))
    }

    @Test func picksTheFrontmostNormalWindowUnderThePoint() {
        let list = [w(1, 0, 0, 500, 500), w(2, 100, 100, 600, 600)] // 1 ở trước
        #expect(WindowPicker.pick(at: ShotPoint(x: 200, y: 200), windows: list, excludingPID: nil)?.id == 1)
        #expect(WindowPicker.pick(at: ShotPoint(x: 600, y: 600), windows: list, excludingPID: nil)?.id == 2)
        #expect(WindowPicker.pick(at: ShotPoint(x: 900, y: 900), windows: list, excludingPID: nil) == nil)
    }

    @Test func ignoresMenuBarDockOverlaysInvisibleTinyAndOwnWindows() {
        let list = [
            w(1, 0, 0, 1000, 30, layer: 24),                 // thanh menu
            w(2, 0, 0, 800, 600, alpha: 0),                  // trong suốt
            w(3, 0, 0, 20, 20),                              // quá nhỏ
            w(4, 0, 0, 800, 600, pid: 42),                   // của chính vflow
            w(5, 0, 0, 800, 600),                            // hợp lệ
        ]
        #expect(WindowPicker.pick(at: ShotPoint(x: 10, y: 10), windows: list, excludingPID: 42)?.id == 5)
    }

    @Test func quartzOriginFlipsTheAppKitFrameAgainstThePrimaryScreenHeight() {
        // Màn hình chính 1329 cao; màn hình phụ nằm phía trên (AppKit y 1329…2769) ⇒ Quartz y âm.
        let secondaryAbove = ShotRect(minX: -249, minY: 1329, width: 2560, height: 1440)
        let o = WindowPicker.quartzOrigin(ofScreenFrame: secondaryAbove, primaryScreenHeight: 1329)
        #expect(o == ShotPoint(x: -249, y: 1329 - 2769))
        let primary = ShotRect(minX: 0, minY: 0, width: 2056, height: 1329)
        #expect(WindowPicker.quartzOrigin(ofScreenFrame: primary, primaryScreenHeight: 1329) == ShotPoint(x: 0, y: 0))
    }

    @Test func localFrameIsRelativeToTheDisplayAndClippedToIt() {
        let display = ShotRect(minX: 0, minY: 0, width: 1000, height: 600)
        let win = w(1, 900, 500, 300, 300)
        let local = WindowPicker.localFrame(of: win, displayQuartzOrigin: ShotPoint(x: 0, y: 0), display: display)
        #expect(local == ShotRect(minX: 900, minY: 500, width: 100, height: 100), "cửa sổ tràn ra ngoài màn hình bị cắt")
        let shifted = WindowPicker.localFrame(of: win, displayQuartzOrigin: ShotPoint(x: 800, y: 400), display: display)
        #expect(shifted == ShotRect(minX: 100, minY: 100, width: 300, height: 300))
        #expect(WindowPicker.localFrame(of: win, displayQuartzOrigin: ShotPoint(x: 5000, y: 0), display: display) == nil)
    }
}

@Suite struct ScreenshotPixelsTests {
    @Test func cropRoundsOutwardAndScalesForRetina() {
        let r = ScreenshotPixels.cropRect(selection: ShotRect(minX: 10.25, minY: 20.5, width: 100, height: 50), scale: 2,
                                          imageWidth: 4000, imageHeight: 2000)
        // x: floor(20.5)=20 … ceil(220.5)=221 ⇒ rộng 201; y: 41 … 141 ⇒ cao 100.
        #expect(r == PixelRect(x: 20, y: 41, width: 201, height: 100))
    }

    @Test func cropIsClampedToTheImageAndNilWhenEmpty() {
        let r = ScreenshotPixels.cropRect(selection: ShotRect(minX: 990, minY: 590, width: 100, height: 100), scale: 1,
                                          imageWidth: 1000, imageHeight: 600)
        #expect(r == PixelRect(x: 990, y: 590, width: 10, height: 10))
        #expect(ScreenshotPixels.cropRect(selection: ShotRect(minX: 2000, minY: 0, width: 10, height: 10), scale: 1,
                                          imageWidth: 1000, imageHeight: 600) == nil)
    }

    @Test func sizeTextReportsRealPixels() {
        #expect(ScreenshotPixels.sizeText(selection: ShotRect(minX: 0, minY: 0, width: 640, height: 360), scale: 2) == "1280 × 720")
    }
}

@Suite struct AnnotationTests {
    func p(_ x: Double, _ y: Double) -> ShotPoint { ShotPoint(x: x, y: y) }

    @Test func rectangleAndEllipseNormalizeAnyDragDirection() {
        let s = AnnotationDraft.shape(tool: .rectangle, from: p(100, 80), to: p(20, 10), constrain: false)
        #expect(s == .rectangle(ShotRect(minX: 20, minY: 10, width: 80, height: 70)))
        #expect(AnnotationDraft.shape(tool: .ellipse, from: p(0, 0), to: p(10, 10), constrain: false) == .ellipse(ShotRect(minX: 0, minY: 0, width: 10, height: 10)))
    }

    @Test func aClickDoesNotCreateAnEmptyShape() {
        for t in [AnnotationTool.rectangle, .ellipse, .mosaic] {
            #expect(AnnotationDraft.shape(tool: t, from: p(5, 5), to: p(6, 6), constrain: false) == nil, "\(t)")
        }
        #expect(AnnotationDraft.shape(tool: .arrow, from: p(5, 5), to: p(7, 6), constrain: false) == nil)
    }

    @Test func shiftMakesSquaresAndSnapsArrowsToMultiplesOf45Degrees() {
        let sq = AnnotationDraft.shape(tool: .rectangle, from: p(10, 10), to: p(90, 40), constrain: true)
        #expect(sq == .rectangle(ShotRect(minX: 10, minY: 10, width: 80, height: 80)))
        let back = AnnotationDraft.shape(tool: .ellipse, from: p(100, 100), to: p(60, 20), constrain: true)
        #expect(back == .ellipse(ShotRect(minX: 20, minY: 20, width: 80, height: 80)), "kéo ngược hướng vẫn vuông, bám góc xuất phát")
        let snapped = AnnotationDraft.snapTo45(from: p(0, 0), to: p(100, 10))
        #expect(abs(snapped.x - 100.4987562) < 0.001 && abs(snapped.y) < 0.001, "gần ngang ⇒ khoá ngang, giữ nguyên độ dài")
        let diag = AnnotationDraft.snapTo45(from: p(0, 0), to: p(50, 60))
        #expect(abs(diag.x - diag.y) < 0.001)
        // mosaic không bị ép vuông
        #expect(AnnotationDraft.shape(tool: .mosaic, from: p(0, 0), to: p(50, 10), constrain: true) == .mosaic(ShotRect(minX: 0, minY: 0, width: 50, height: 10)))
    }

    @Test func penDropsNearDuplicatePointsAndNeedsTwoPoints() {
        var pts: [ShotPoint] = []
        let first = AnnotationDraft.penAppend(&pts, p(0, 0))
        let nearDuplicate = AnnotationDraft.penAppend(&pts, p(0.5, 0.5))
        let second = AnnotationDraft.penAppend(&pts, p(5, 5))
        #expect(first && second)
        #expect(!nearDuplicate, "quá gần điểm cuối")
        #expect(AnnotationDraft.penShape([p(0, 0)]) == nil)
        #expect(AnnotationDraft.penShape(pts) == .pen(pts))
        var many: [ShotPoint] = (0..<AnnotationDraft.maxPenPoints).map { p(Double($0) * 2, 0) }
        let overflow = AnnotationDraft.penAppend(&many, p(1e6, 0))
        #expect(!overflow, "nét bút có trần số điểm")
    }

    @Test func blankTextCreatesNoAnnotation() {
        #expect(AnnotationDraft.textShape("  \n ", origin: p(0, 0)) == nil)
        #expect(AnnotationDraft.textShape("Xin chào", origin: p(3, 4)) == .text("Xin chào", origin: p(3, 4)))
    }

    @Test func undoRedoWalkTheHistoryAndANewAnnotationClearsRedo() {
        var s = AnnotationStack()
        func a(_ i: Double) -> Annotation { Annotation(shape: .rectangle(ShotRect(minX: i, minY: 0, width: 10, height: 10)), color: .red, width: .medium) }
        #expect(!s.canUndo && !s.canRedo)
        let emptyUndo = s.undo(), emptyRedo = s.redo()
        #expect(!emptyUndo && !emptyRedo)
        s.add(a(1)); s.add(a(2)); s.add(a(3))
        let u1 = s.undo(), u2 = s.undo()
        #expect(u1 && u2)
        #expect(s.items == [a(1)] && s.canRedo)
        let r1 = s.redo()
        #expect(r1)
        #expect(s.items == [a(1), a(2)])
        let u3 = s.undo()
        #expect(u3)
        s.add(a(9))
        #expect(s.items == [a(1), a(9)])
        #expect(!s.canRedo, "thêm mới sau khi hoàn tác xoá nhánh làm lại")
    }

    @Test func stackKeepsTheNewestWhenFull() {
        var s = AnnotationStack()
        for i in 0..<(AnnotationStack.maxCount + 5) {
            s.add(Annotation(shape: .rectangle(ShotRect(minX: Double(i), minY: 0, width: 5, height: 5)), color: .blue, width: .small))
        }
        #expect(s.items.count == AnnotationStack.maxCount)
        #expect(s.items.last?.shape == .rectangle(ShotRect(minX: Double(AnnotationStack.maxCount + 4), minY: 0, width: 5, height: 5)))
    }

    @Test func arrowHeadIsSymmetricAboutTheShaftAndTipIsTheEndPoint() throws {
        let g = try #require(ArrowGeometry.make(from: p(0, 0), to: p(100, 0), lineWidth: 4))
        #expect(g.tip == p(100, 0))
        #expect(abs(g.left.x - g.right.x) < 1e-9 && abs(g.left.y + g.right.y) < 1e-9, "hai cánh đối xứng qua thân ngang")
        #expect(g.left.x < g.tip.x, "cánh nằm SAU mũi nhọn")
        #expect(g.shaftEnd.x > g.left.x && g.shaftEnd.x < g.tip.x, "thân dừng trong đầu mũi tên, không lòi qua mũi nhọn")
        #expect(ArrowGeometry.make(from: p(0, 0), to: p(2, 1), lineWidth: 4) == nil)
        let thick = try #require(ArrowGeometry.make(from: p(0, 0), to: p(100, 0), lineWidth: 6))
        #expect(thick.left.y.magnitude > g.left.y.magnitude, "nét dày ⇒ đầu mũi tên lớn hơn")
    }

    @Test func shortArrowHeadNeverExceedsTheArrowItself() throws {
        let g = try #require(ArrowGeometry.make(from: p(0, 0), to: p(10, 0), lineWidth: 6))
        #expect(g.left.x >= 0, "đầu mũi tên không vượt quá điểm bắt đầu khi mũi tên rất ngắn")
    }

    @Test func everyToolAndColorHasAStableTitle() {
        #expect(Set(AnnotationTool.allCases.map(\.symbol)).count == AnnotationTool.allCases.count, "mỗi công cụ một biểu tượng riêng")
        #expect(Set(AnnotationTool.allCases.map(\.title)).count == AnnotationTool.allCases.count)
        for c in ShotColor.allCases { #expect((0...1).contains(c.rgb.r) && (0...1).contains(c.rgb.g) && (0...1).contains(c.rgb.b)) }
        #expect(StrokeWidth.small.lineWidth < StrokeWidth.medium.lineWidth && StrokeWidth.medium.lineWidth < StrokeWidth.large.lineWidth)
        #expect(StrokeWidth.small.fontSize < StrokeWidth.large.fontSize && StrokeWidth.small.mosaicBlock < StrokeWidth.large.mosaicBlock)
        #expect(StrokeWidth.small.highlightWidth < StrokeWidth.large.highlightWidth)
    }

    @Test func maskingToolsHaveNoColorAndRedactHasNoWidthEither() {
        #expect(!AnnotationTool.mosaic.usesColor && !AnnotationTool.redact.usesColor)
        #expect(AnnotationTool.pen.usesColor && AnnotationTool.highlighter.usesColor && AnnotationTool.step.usesColor)
        #expect(!AnnotationTool.redact.usesWidth && AnnotationTool.mosaic.usesWidth)
    }

    @Test func mosaicBlocksAreLargeEnoughToHideSmallText() {
        for w in StrokeWidth.allCases { #expect(w.mosaicBlock >= 10, "ô nhỏ hơn 10 điểm có thể khôi phục chữ nhỏ") }
    }

    @Test func redactAndCurvedArrowDraftsFollowTheirRectAndArrowRules() {
        let r = AnnotationDraft.shape(tool: .redact, from: p(50, 40), to: p(10, 10), constrain: true)
        #expect(r == .redact(ShotRect(minX: 10, minY: 10, width: 40, height: 30)), "che kín không bị ép vuông")
        #expect(AnnotationDraft.shape(tool: .redact, from: p(5, 5), to: p(6, 6), constrain: false) == nil)
        let c = AnnotationDraft.shape(tool: .curvedArrow, from: p(0, 0), to: p(100, 10), constrain: true)
        guard case .curvedArrow(let from, let to)? = c else { Issue.record("không ra mũi tên cong"); return }
        #expect(from == p(0, 0) && abs(to.y) < 0.001, "giữ ⇧ ⇒ khoá ngang")
        #expect(AnnotationDraft.shape(tool: .curvedArrow, from: p(0, 0), to: p(3, 3), constrain: false) == nil)
        #expect(AnnotationDraft.shape(tool: .step, from: p(0, 0), to: p(50, 50), constrain: false) == nil, "số bước dựng khi bấm, không khi kéo")
        #expect(AnnotationDraft.shape(tool: .highlighter, from: p(0, 0), to: p(50, 50), constrain: false) == nil)
        #expect(AnnotationDraft.highlightShape([p(0, 0)]) == nil)
        #expect(AnnotationDraft.highlightShape([p(0, 0), p(9, 9)]) == .highlight([p(0, 0), p(9, 9)]))
    }

    @Test func stepNumbersAreTheHighestPlusOneSoUndoReusesTheNumber() {
        var s = AnnotationStack()
        func step(_ n: Int) -> Annotation { Annotation(shape: .step(number: n, center: p(Double(n) * 10, 5)), color: .red, width: .medium) }
        #expect(s.nextStepNumber == 1)
        s.add(step(1)); s.add(step(2)); s.add(step(3))
        #expect(s.nextStepNumber == 4)
        s.undo()
        #expect(s.nextStepNumber == 3, "hoàn tác bước 3 ⇒ bước kế tiếp lại là 3")
        s.add(Annotation(shape: .rectangle(ShotRect(minX: 0, minY: 0, width: 5, height: 5)), color: .red, width: .small))
        #expect(s.nextStepNumber == 3, "chú thích khác không làm nhảy số")
    }

    @Test func groupedAnnotationsUndoAndRedoAsOneStep() {
        var s = AnnotationStack()
        func rect(_ x: Double) -> Annotation { Annotation(shape: .redact(ShotRect(minX: x, minY: 0, width: 5, height: 5)), color: .black, width: .medium) }
        s.add(rect(0))
        s.addGroup([rect(10), rect(20), rect(30)])
        s.add(rect(40))
        #expect(s.items.count == 5)
        s.undo()                              // gỡ rect(40) lẻ
        #expect(s.items.count == 4)
        s.undo()                              // gỡ CẢ nhóm 3 ô
        #expect(s.items.map { $0.shape } == [rect(0).shape], "một lần hoàn tác gỡ hết nhóm")
        s.redo()
        #expect(s.items.count == 4 && s.items.dropFirst().allSatisfy { $0.group != 0 }, "làm lại trả lại cả nhóm")
        s.undo()
        s.add(rect(99))
        #expect(!s.canRedo, "thêm mới xoá nhánh làm lại, kể cả nhóm")
        var empty = AnnotationStack()
        empty.addGroup([])
        #expect(!empty.canUndo, "nhóm rỗng không tạo bước")
    }

    @Test func twoGroupsStayDistinct() {
        var s = AnnotationStack()
        func r(_ x: Double) -> Annotation { Annotation(shape: .redact(ShotRect(minX: x, minY: 0, width: 5, height: 5)), color: .black, width: .medium) }
        s.addGroup([r(0), r(10)])
        s.addGroup([r(20), r(30)])
        s.undo()
        #expect(s.items.count == 2, "chỉ gỡ nhóm thứ hai, hai nhóm liền kề không dính nhau")
    }

    @Test func stepMarkerPicksReadableTextAndShrinksTwoDigits() {
        #expect(StepMarker.textColor(on: .yellow) == .black && StepMarker.textColor(on: .white) == .black)
        for c in [ShotColor.red, .green, .blue, .black] { #expect(StepMarker.textColor(on: c) == .white, "\(c)") }
        #expect(StepMarker.radius(for: .small) < StepMarker.radius(for: .large))
        #expect(StepMarker.fontSize(number: 12, radius: 14) < StepMarker.fontSize(number: 3, radius: 14))
    }

    @Test func curvedArrowBendsToOppositeSidesWhenTheDragIsReversedAndEndsTangentToTheCurve() throws {
        let fwd = try #require(CurvedArrowGeometry.make(from: p(0, 0), to: p(100, 0), lineWidth: 4))
        let back = try #require(CurvedArrowGeometry.make(from: p(100, 0), to: p(0, 0), lineWidth: 4))
        #expect(fwd.control.y.magnitude > 20 && abs(fwd.control.x - 50) < 0.001)
        #expect(fwd.control.y == -back.control.y && fwd.control.y > 0, "kéo ngược chiều ⇒ cong sang bên đối diện của đường thẳng, cùng độ cong")
        #expect(fwd.tip == p(100, 0))
        // Cánh đối xứng quanh tiếp tuyến cuối, và nằm SAU mũi nhọn theo tiếp tuyến.
        let tx = fwd.tip.x - fwd.control.x, ty = fwd.tip.y - fwd.control.y
        let tl = hypot(tx, ty)
        let toLeft = (fwd.left.x - fwd.tip.x) * tx / tl + (fwd.left.y - fwd.tip.y) * ty / tl
        #expect(toLeft < 0, "cánh nằm sau mũi nhọn")
        #expect(abs(hypot(fwd.left.x - fwd.tip.x, fwd.left.y - fwd.tip.y) - hypot(fwd.right.x - fwd.tip.x, fwd.right.y - fwd.tip.y)) < 1e-9, "hai cánh đối xứng")
        #expect(CurvedArrowGeometry.make(from: p(0, 0), to: p(3, 3), lineWidth: 4) == nil)
    }
}

@Suite struct ScreenshotChordCollisionTests {
    @Test func noScreenshotChordCollidesWithReinsertOrWithEachOther() {
        let all = ReinsertChordPreset.allCases.map(\.chord)
            + ScreenshotChordPreset.allCases.map(\.chord)
            + ScreenshotRepeatChordPreset.allCases.map(\.chord)
        for (i, a) in all.enumerated() {
            for b in all[(i + 1)...] { #expect(a != b, "hai tổ hợp phím trùng nhau") }
        }
        #expect(ScreenshotRepeatChordPreset.matching(ScreenshotRepeatChordPreset.defaultChord) == .controlCommandR)
        for p in ScreenshotRepeatChordPreset.allCases { #expect(p.chord.command, "\(p)") }
    }
}

@Suite struct ScreenshotNamingAndChordTests {
    @Test func fileNameUsesTheGivenTimeZoneAndIsAscii() {
        let newYear = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
        #expect(ScreenshotNaming.fileName(date: newYear, timeZone: TimeZone(identifier: "UTC")!) == "vflow-screenshot-2026-01-01-000000.png")
        let vn = ScreenshotNaming.fileName(date: newYear, timeZone: TimeZone(identifier: "Asia/Ho_Chi_Minh")!)
        #expect(vn == "vflow-screenshot-2026-01-01-070000.png", "UTC+7")
        #expect(vn.allSatisfy { $0.isASCII })
    }

    @Test func defaultPresetMatchesItsChordAndPresetsNeverCollideWithReinsert() {
        #expect(ScreenshotChordPreset.matching(ScreenshotChordPreset.defaultChord) == .controlCommandA)
        let reinsert = ReinsertChordPreset.allCases.map(\.chord)
        for p in ScreenshotChordPreset.allCases {
            #expect(!reinsert.contains(p.chord), "\(p) trùng tổ hợp Chèn lại câu")
            #expect(ScreenshotChordPreset.matching(p.chord) == p)
        }
        #expect(ScreenshotChordPreset.matching(HotkeyChord(keyCode: 5)) == nil)
    }

    @Test func everyPresetNeedsCommandSoTheListenOnlyTapNeverLeaksACharacter() {
        for p in ScreenshotChordPreset.allCases { #expect(p.chord.command, "\(p)") }
    }
}
