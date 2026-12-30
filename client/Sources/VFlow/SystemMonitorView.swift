import SwiftUI
import VFlowCore

/// Mục "Tài nguyên máy" trong cửa sổ chính. `active`: cửa sổ đang mở (đóng cửa sổ không gỡ view, nên phải báo riêng).
struct SystemMonitorView: View {
    @ObservedObject var monitor: SystemMonitor
    let active: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            PageHeader(title: "Tài nguyên máy", subtitle: "Cập nhật mỗi 2 giây, số liệu chỉ nằm trên máy này") {
                Button("Mở Activity Monitor") { ActivityMonitor.open() }
            }
            runnerCard
            Grid(horizontalSpacing: Theme.Spacing.md, verticalSpacing: Theme.Spacing.md) {
                GridRow {
                    CPUMetric(monitor: monitor).metricCard()
                    MemoryMetric(monitor: monitor).metricCard()
                }
                GridRow {
                    NetworkMetric(monitor: monitor, fillsHeight: true).metricCard()
                    VStack(spacing: Theme.Spacing.md) {
                        DiskMetric(monitor: monitor).metricCard()
                        if monitor.battery != nil { BatteryMetric(monitor: monitor).metricCard() }
                    }
                }
            }
        }
        .task(id: active) { if active { await monitor.watch() } }
    }

    private var runnerCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.lg) {
                RunnerPreview(load: monitor.load).fixedSize().accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dê chạy trên thanh menu").font(.headline)
                    Text("CPU và bộ nhớ dùng càng nhiều, dê chạy càng nhanh. Bấm vào dê để xem số liệu.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Hiện dê trên thanh menu", isOn: $monitor.runnerEnabled).labelsHidden().toggleStyle(.switch)
            }
            if monitor.runnerEnabled {
                HStack(spacing: Theme.Spacing.sm) {
                    Text("Số bên cạnh dê").font(.callout)
                    Picker("Số bên cạnh dê", selection: $monitor.runnerText) {
                        ForEach(RunnerText.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
        }
        .cardBackground()
    }
}

/// Bảng nhỏ mở ra khi bấm vào dê.
struct SystemMonitorPanel: View {
    @ObservedObject var monitor: SystemMonitor
    let openApp: () -> Void
    let openActivityMonitor: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            CPUMetric(monitor: monitor)
            Divider()
            MemoryMetric(monitor: monitor)
            Divider()
            NetworkMetric(monitor: monitor)
            Divider()
            DiskMetric(monitor: monitor)
            if monitor.battery != nil {
                Divider()
                BatteryMetric(monitor: monitor)
            }
            Divider()
            HStack {
                Button("Mở vflow", action: openApp)
                Spacer()
                Button("Mở Activity Monitor", action: openActivityMonitor)
            }
        }
        .padding(Theme.Spacing.lg)
        .frame(width: 300)
        .task { await monitor.watch() }
    }
}

@MainActor
enum ActivityMonitor {
    static func open() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
}

private struct RunnerPreview: NSViewRepresentable {
    let load: Double
    func makeNSView(context: Context) -> RunnerView { RunnerView(scale: 2) }
    func updateNSView(_ view: RunnerView, context: Context) { view.setPace(load: load) }
}

private struct CPUMetric: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        MetricBlock(title: "CPU", symbol: "cpu", value: monitor.cpu.map { MetricFormat.percent($0.total) },
                    detail: monitor.cpu.map { "Ứng dụng \(MetricFormat.percent($0.user)), hệ thống \(MetricFormat.percent($0.system))" }) {
            HistoryGraph(series: [monitor.cpuHistory.values], ceiling: 1)
        }
    }
}

private struct MemoryMetric: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        MetricBlock(title: "Bộ nhớ", symbol: "memorychip", value: monitor.memory.map { MetricFormat.percent($0.fraction) },
                    detail: monitor.memory.map { usage in
                        let swap = usage.swap > 0 ? ", tráo đổi \(MetricFormat.memory(usage.swap))" : ""
                        return "\(MetricFormat.memory(usage.used)) trên \(MetricFormat.memory(usage.total))\(swap)"
                    },
                    status: monitor.memory?.pressure.map { ($0.title, $0 != .normal) }) {
            HistoryGraph(series: [monitor.memoryHistory.values], ceiling: 1)
        }
    }
}

private struct NetworkMetric: View {
    @ObservedObject var monitor: SystemMonitor
    /// Thẻ cao hơn nội dung (nằm cạnh hai thẻ xếp chồng) thì đồ thị giãn cho đầy.
    var fillsHeight = false

    var body: some View {
        let received = monitor.receivedHistory.values, sent = monitor.sentHistory.values
        MetricBlock(title: "Mạng", symbol: "network", value: monitor.network.map { "↓ " + MetricFormat.rate($0.received) },
                    detail: monitor.network.map { "↑ " + MetricFormat.rate($0.sent) }) {
            // Trần tối thiểu 100 KB/giây để lưu lượng nền lặt vặt không vẽ thành núi.
            HistoryGraph(series: [received, sent], ceiling: max(100_000, received.max() ?? 0, sent.max() ?? 0), fillsHeight: fillsHeight)
        }
    }
}

private struct DiskMetric: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        MetricBlock(title: "Ổ đĩa", symbol: "internaldrive", value: monitor.disk.map { MetricFormat.percent($0.fraction) },
                    detail: monitor.disk.map { "Còn trống \(MetricFormat.file($0.free)) trên \(MetricFormat.file($0.total))" }) {
            LevelBar(fraction: monitor.disk?.fraction ?? 0)
        }
    }
}

private struct BatteryMetric: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        MetricBlock(title: "Pin", symbol: monitor.battery?.isCharging == true ? "battery.100percent.bolt" : "battery.75percent",
                    value: monitor.battery.map { MetricFormat.percent($0.fraction) }, detail: monitor.battery?.detail) {
            LevelBar(fraction: monitor.battery?.fraction ?? 0)
        }
    }
}

/// Khung chung của một số liệu: tên, con số lớn, hình vẽ, một dòng chi tiết.
private struct MetricBlock<Graph: View>: View {
    let title: String
    let symbol: String
    let value: String?
    let detail: String?
    var status: (text: String, warns: Bool)?
    @ViewBuilder let graph: Graph

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: symbol).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(value ?? "–").font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            graph.accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline) {
                Text(detail ?? "Đang đo…").monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: Theme.Spacing.sm)
                if let status { Text(status.text).foregroundStyle(status.warns ? Theme.warningText : Color.secondary) }
            }
            .font(.caption)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct LevelBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(Color.primary.opacity(0.08))
            Capsule().fill(Theme.accent.opacity(0.75)).frame(width: max(proxy.size.width * fraction, 4))
        }
        .frame(height: 6)
    }
}

/// Đồ thị các mẫu gần nhất, mẫu mới nhất ở mép phải. Chuỗi đầu tô màu nhấn, chuỗi sau chỉ là nét xám.
private struct HistoryGraph: View {
    let series: [[Double]]
    let ceiling: Double
    var fillsHeight = false

    var body: some View {
        Canvas { context, size in
            for (index, values) in series.enumerated().reversed() where values.count > 1 {
                let step = size.width / CGFloat(MetricHistory.capacity - 1)
                let start = size.width - step * CGFloat(values.count - 1)
                var line = Path()
                for (i, value) in values.enumerated() {
                    let point = CGPoint(x: start + step * CGFloat(i), y: 1 + (size.height - 2) * (1 - min(1, value / ceiling)))
                    if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                if index == 0 {
                    var area = line
                    area.addLine(to: CGPoint(x: size.width, y: size.height))
                    area.addLine(to: CGPoint(x: start, y: size.height))
                    area.closeSubpath()
                    context.fill(area, with: .color(Theme.accent.opacity(0.18)))
                }
                context.stroke(line, with: .color(index == 0 ? Theme.accent : .secondary), lineWidth: 1.5)
            }
        }
        .frame(minHeight: 40, idealHeight: 40, maxHeight: fillsHeight ? .infinity : 40)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private extension View {
    func metricCard() -> some View { frame(maxHeight: .infinity, alignment: .top).cardBackground() }
}
