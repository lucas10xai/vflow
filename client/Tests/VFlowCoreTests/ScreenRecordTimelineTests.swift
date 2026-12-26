import Foundation
import Testing
import VFlowCore

@Suite struct ScreenRecordTimelineTests {
    @Test func cannotResumeAfterStoppingOrStartWithoutSelectingSource() {
        var state = ScreenRecordState()
        #expect(!{ state.apply(.start) }())
        #expect({ state.apply(.select) }())
        #expect({ state.apply(.start) }())
        #expect(!{ state.apply(.pause) }())
        #expect({ state.apply(.ready) }())
        #expect({ state.apply(.pause) }())
        #expect({ state.apply(.resume) }())
        #expect({ state.apply(.pause) }())
        #expect({ state.apply(.stop) }())
        #expect(!{ state.apply(.resume) }())
        #expect(!{ state.apply(.ready) }())
        #expect(!{ state.apply(.stop) }())
        #expect(state.phase == .finishing)
        #expect({ state.apply(.close) }())
        #expect(state.phase == .idle)
    }

    @Test func cancelledPickerDoesNotCreateAFinishingRecording() {
        var state = ScreenRecordState()
        #expect({ state.apply(.select) }())
        #expect(!{ state.apply(.stop) }())
        #expect({ state.apply(.close) }())
        #expect(state.phase == .idle)
    }

    @Test func timestampsOmitEveryPauseAndRejectQueuedSamplesFromBeforeResume() {
        var time = ScreenRecordTimeline(origin: 100)
        #expect(time.mediaTime(for: 99.5) == nil)
        #expect(time.mediaTime(for: 101.25) == 1.25)
        time.pause(at: 102)
        #expect(time.mediaTime(for: 109) == nil)
        #expect(time.elapsed(at: 109) == 2)
        time.resume(at: 110)
        #expect(time.mediaTime(for: 109.75) == nil)
        #expect(time.mediaTime(for: 111.5) == 3.5)
        time.pause(at: 112)
        time.resume(at: 130)
        #expect(time.mediaTime(for: 131.5) == 5.5)
    }

    @Test func outputUsesNativeRetinaPixelsAndEvenH264Dimensions() throws {
        let retina = try #require(ScreenRecordDimensions(width: 801.5, height: 601.5, pointPixelScale: 2, maxEdge: 3840))
        #expect(retina.width == 1602)
        #expect(retina.height == 1202)
        let gif = try #require(ScreenRecordDimensions(width: 1440, height: 900, pointPixelScale: 2, maxEdge: 720))
        #expect(gif.width == 720)
        #expect(gif.height == 450)
        #expect(ScreenRecordDimensions(width: 0.1, height: 20, pointPixelScale: 2, maxEdge: 720) == nil)
    }

    @Test func cropUsesDisplayLocalPointsAndFlipsTheYAxisEvenAbovePrimaryDisplay() {
        let display = CGRect(x: -1000, y: 800, width: 1000, height: 900)
        let dragSelection = CGRect(x: -1050, y: 1300, width: 400, height: 500)
        let crop = ScreenRecordDimensions.sourceRect(selection: dragSelection, display: display)
        #expect(crop == CGRect(x: 0, y: 0, width: 350, height: 400))
        let inner = CGRect(x: -700, y: 910, width: 50, height: 100)
        #expect(ScreenRecordDimensions.sourceRect(selection: inner, display: display) == CGRect(x: 300, y: 690, width: 50, height: 100))
    }
}
