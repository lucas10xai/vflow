import Foundation
import Testing
@testable import VFlowCore

@Suite struct StudioProjectTests {
    private func project(_ duration: Double = 10) -> StudioProject {
        StudioProject(name: "thử", createdAt: Date(timeIntervalSince1970: 0), width: 1920, height: 1080, duration: duration)
    }

    @Test func cuttingAndSpeedKeepOverlaysOnTheirScene() {
        var p = project()
        let step1 = p.cut(from: 2, to: 4)
        #expect(step1)
        #expect(p.clips.map(\.start) == [0, 4] && p.clips.map(\.end) == [2, 10])
        p.clips[1].speed = 2
        let timeline = p.timeline
        #expect(timeline.duration == 5)
        #expect(timeline.locate(1)?.source == 1)
        #expect(timeline.locate(3)?.source == 6)
        #expect(timeline.locate(99)?.source == 10, "quá cuối thì đứng ở khung cuối")
        #expect(timeline.ranges(from: 6, to: 8) == [3...4])
        #expect(timeline.ranges(from: 2.5, to: 3.5).isEmpty, "cảnh đã cắt thì phần phủ của nó cũng mất")
        #expect(timeline.ranges(from: 1, to: 6) == [1...2, 2...3], "vắt qua chỗ cắt thì chia hai")
    }

    @Test func splittingRespectsEdgesAndNeverEmptiesTheMovie() {
        var p = project()
        let step2 = p.split(at: 4)
        #expect(step2)
        let step3 = p.split(at: 4.05)
        #expect(!step3, "quá sát mép")
        #expect(p.timeline.duration == 10)
        let step4 = p.removeClip(p.clips[0].id)
        #expect(step4)
        let step5 = p.removeClip(p.clips[0].id)
        #expect(!step5, "đoạn cuối cùng không được xoá")
        let step6 = p.cut(from: 0, to: 10)
        #expect(!step6)
        #expect(p.clips.map(\.start) == [4])
        let step7 = p.cut(from: 1, to: 3)
        #expect(!step7, "chỗ đã cắt rồi thì không đổi gì")
    }

    @Test func clicksGroupIntoZoomsAndTheStopClickIsIgnored() {
        let zooms = StudioZoom.automatic(clicks: [2, 3, 12, 29.8], duration: 30)
        #expect(zooms.map(\.start) == [1.5, 11.5])
        #expect(zooms.map(\.end) == [4.8, 13.8])
        #expect(StudioZoom.automatic(clicks: [], duration: 30).isEmpty)
        #expect(StudioZoom.automatic(clicks: [0.1], duration: 30).first?.start == 0)
    }

    @Test func zoomRampsInHoldsAndReturns() {
        let motion = StudioMotion(input: nil, zooms: [StudioZoom(start: 3, end: 6, amount: 2, focus: StudioPoint(x: 0.9, y: 0.2))], style: .init(), duration: 10)
        #expect(motion.viewport(at: 0).scale == 1)
        #expect(abs(motion.viewport(at: 4.5).scale - 2) < 0.001)
        #expect(motion.viewport(at: 9.9).scale < 1.001)
        let steps = stride(from: 2.0, to: 4.0, by: 1 / 60).map { motion.viewport(at: $0).scale }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $1 >= $0 - 1e-9 && $1 - $0 < 0.06 }, "phóng vào đều, không giật")
        #expect(abs(motion.viewport(at: 2.5).focus.x - 0.9) < 0.001, "điểm nhìn đứng yên trong lúc phóng")
        let back = StudioMotion(input: nil, zooms: [StudioZoom(start: 2, end: 4, amount: 2), StudioZoom(start: 4, end: 6, amount: 3)], style: .init(), duration: 10)
        #expect(stride(from: 3.0, to: 5.0, by: 0.05).allSatisfy { back.viewport(at: $0).scale > 1.99 }, "hai zoom liền nhau không thu ra giữa chừng")
    }

    @Test func smoothedCursorStillLandsOnTheClick() {
        var input = StudioInput(pointWidth: 1000)
        input.moves = (0..<60).map { .init(time: Double($0) / 60, x: Double($0) / 60, y: 0.5) } + [.init(time: 1, x: 1, y: 0.5)]
        input.clicks = [.init(time: 1.5, x: 1, y: 0.5)]
        var style = StudioStyle()
        style.hidesIdleCursor = true
        let motion = StudioMotion(input: input, zooms: [], style: style, duration: 6)
        #expect(abs(motion.cursor(at: 0.5).position.x - 0.5) < 0.02, "không trễ so với tay")
        #expect(abs(motion.cursor(at: 1.5).position.x - 1) < 0.001)
        #expect(motion.cursor(at: 1.5).opacity > 0.99)
        #expect(motion.cursor(at: 5).opacity < 0.01, "đứng yên lâu thì ẩn")
        #expect(input.click(at: 1.6)?.age ?? 9 < 0.11)
        #expect(input.click(at: 1.4) == nil && input.click(at: 2.5) == nil)
    }

    @Test func onlyShortcutsAreEverRecorded() {
        func label(_ text: String, _ code: UInt16 = 0, command: Bool = false, control: Bool = false, option: Bool = false, shift: Bool = false) -> String? {
            StudioInput.keyLabel(characters: text, keyCode: code, command: command, control: control, option: option, shift: shift)
        }
        #expect(label("a") == nil && label("A", shift: true) == nil && label("å", option: true) == nil && label("1") == nil, "chữ gõ thường có thể là mật khẩu")
        #expect(label("s", 1, command: true, shift: true) == "⇧⌘S")
        #expect(label("\u{1b}", 53) == "esc")
        #expect(label("\r", 36, command: true) == "⌘↩")
        #expect(label("", 0, command: true) == nil)
    }

    @Test func zoomedCardNeverUncoversItsOldPlace() {
        let canvas = CGSize(width: 1920, height: 1080), card = StudioLayout.fit(width: 1600, height: 1000, in: CGRect(x: 60, y: 60, width: 1800, height: 960))
        #expect(abs(card.width / card.height - 1.6) < 0.001 && card.height == 960)
        for focus in [StudioPoint(x: 0, y: 0), .init(x: 1, y: 1), .init(x: 0.5, y: 0.5), .init(x: 1, y: 0)] {
            let zoomed = StudioLayout.zoomed(card, scale: 2, focus: focus, canvas: canvas)
            #expect(zoomed.insetBy(dx: -0.01, dy: -0.01).contains(card))
        }
        let corner = StudioLayout.zoomed(card, scale: 2, focus: .init(x: 0, y: 0), canvas: canvas)
        #expect(corner.maxY == card.maxY && corner.minY < card.minY - 900, "góc trên-trái: mép trên giữ nguyên, phần dưới bị đẩy ra ngoài")
    }

    @Test func canvasSizesAreEvenAndMatchTheAspect() {
        var p = project()
        #expect(p.canvasSize(shortEdge: 1080) == CGSize(width: 1920, height: 1080))
        p.style.aspect = .vertical
        #expect(p.canvasSize(shortEdge: 1080) == CGSize(width: 1080, height: 1920))
        p.style.aspect = .original
        (p.width, p.height) = (3024, 1964)
        let size = p.canvasSize(shortEdge: 1080)
        #expect(Int(size.width) % 2 == 0 && abs(size.width / size.height - 3024.0 / 1964) < 0.002)
    }

    @Test func projectAndInputSurviveSaving() throws {
        var p = project()
        p.zooms = [StudioZoom(start: 1, end: 2, focus: .init(x: 0.1, y: 0.2))]
        p.style.background = .image("nen.jpg")
        p.cues = [TranscriptCue(startMs: 0, endMs: 900, text: "Xin chào")]
        #expect(try JSONDecoder().decode(StudioProject.self, from: JSONEncoder().encode(p)) == p)
        var input = StudioInput(pointWidth: 1512)
        input.moves = [.init(time: 0.0166, x: 0.25, y: 0.75)]
        input.cursors = [.init(width: 17, height: 23, hotX: 4, hotY: 4)]
        #expect(try JSONDecoder().decode(StudioInput.self, from: JSONEncoder().encode(input)) == input)
    }
}
