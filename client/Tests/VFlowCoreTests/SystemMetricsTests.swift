import Foundation
import Testing
@testable import VFlowCore

@Suite struct SystemMetricsTests {
    @Test func cpuLoadCountsOnlyTheTicksBetweenTwoReadings() throws {
        let before = CPUTicks(user: 1_000, system: 500, idle: 8_000, nice: 0)
        let load = try #require(CPUTicks(user: 1_030, system: 510, idle: 8_050, nice: 10).load(since: before))
        #expect(abs(load.user - 0.4) < 1e-9, "tiến trình ưu tiên thấp tính vào phần ứng dụng")
        #expect(abs(load.system - 0.1) < 1e-9)
        #expect(before.load(since: before) == nil, "không có nhịp mới thì chưa biết, không phải 0%")
    }

    @Test func cpuLoadSurvivesTheCounterWrappingAround() throws {
        let before = CPUTicks(user: .max - 9, system: 0, idle: .max - 29, nice: 0)
        let load = try #require(CPUTicks(user: 10, system: 0, idle: 50, nice: 0).load(since: before))
        #expect(abs(load.total - 0.2) < 1e-9)
    }

    @Test func networkRateIsPerSecondAndNeverNegative() throws {
        let before = NetworkCounters(received: 1_000, sent: 5_000)
        #expect(NetworkCounters(received: 5_000, sent: 4_000).rate(since: before, seconds: 2) == NetworkRate(received: 2_000, sent: 0),
                "rút cổng mạng làm bộ đếm tụt lại")
        #expect(before.rate(since: before, seconds: 0) == nil)
    }

    @Test func historyKeepsOnlyTheNewestSamplesInOrder() {
        var history = MetricHistory()
        for i in 0..<(MetricHistory.capacity + 5) { history.append(Double(i)) }
        #expect(history.values.count == MetricHistory.capacity)
        #expect(history.values.first == 5)
        #expect(history.values.last == Double(MetricHistory.capacity + 4))
    }

    @Test func aSampleTakenHalfAsOftenFillsTwoPointsSoTheTimeAxisStaysTrue() {
        var history = MetricHistory()
        history.append(1)
        for i in 0..<MetricHistory.capacity { history.append(Double(i), points: 2) }
        #expect(history.values.count == MetricHistory.capacity)
        #expect(history.values.suffix(4) == [58, 58, 59, 59])
    }

    @Test func goatRunsFasterWithEitherCPUOrMemoryButNeverStopsOrRunsAway() {
        func strides(_ cpu: Double, _ memory: Double) -> Double { RunnerPace.strides(load: RunnerPace.load(cpu: cpu, memory: memory)) }
        #expect(strides(0, 0) > 0)
        #expect(strides(0.8, 0.5) > strides(0.2, 0.5))
        #expect(strides(0.2, 0.95) > strides(0.2, 0.8))
        #expect(strides(0.5, 0.95) > strides(0.2, 0.95), "bộ nhớ đầy không được che mất thay đổi của CPU")
        #expect(strides(0.2, 0.6) == strides(0.2, 0.3), "bộ nhớ ở mức bình thường không tính")
        #expect(strides(9, 9) == strides(1, 1))
        #expect(strides(.nan, .nan) == strides(0, 0))
    }

    @Test func batteryTextTellsChargingFromPluggedInFromDraining() {
        func detail(_ charging: Bool, _ ac: Bool, _ minutes: Int?) -> String {
            BatteryStatus(fraction: 0.5, isCharging: charging, onAC: ac, minutesRemaining: minutes).detail
        }
        #expect(detail(true, true, 65) == "Đang sạc, đầy sau 1 giờ 5 phút")
        #expect(detail(false, true, nil) == "Đang cắm sạc")
        #expect(detail(false, false, 42) == "Còn khoảng 42 phút")
        #expect(detail(false, false, nil) == "Đang dùng pin")
    }

    @Test func sizesUseVietnameseDecimalsAndTheRightBase() {
        #expect(MetricFormat.memory(17_179_869_184) == "16 GB")
        #expect(MetricFormat.file(1_500_000) == "1,5 MB")
        #expect(MetricFormat.rate(0).hasPrefix("0 "))
    }

    /// Đọc số thật của máy đang chạy test: bắt lỗi sai cấu trúc hệ thống (offset, kích thước) mà phép tính thuần không thấy.
    @Test func samplerReadsPlausibleValuesFromThisMachine() throws {
        let ticks = try #require(SystemSampler.cpuTicks())
        #expect(ticks.idle > 0)
        let memory = try #require(SystemSampler.memory())
        #expect(memory.used > memory.total / 50 && memory.used <= memory.total)
        let disk = try #require(SystemSampler.disk())
        #expect(disk.free > 0 && disk.free <= disk.total)
        #expect(SystemSampler.network() != nil)
        if let battery = SystemSampler.battery() { #expect((0...1).contains(battery.fraction)) }
    }
}
