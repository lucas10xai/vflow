import Darwin
import Foundation
import IOKit.ps
import os

/// Đọc số liệu máy bằng API công khai của macOS. Không cần quyền, không chạy tiến trình con.
public enum SystemSampler {
    public static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return CPUTicks(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    /// "Đang dùng" theo cách tính của Activity Monitor: bộ nhớ ứng dụng + phần ghim + phần nén.
    public static func memory() -> MemoryUsage? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let internalPages = UInt64(info.internal_page_count), purgeable = UInt64(info.purgeable_count)
        let pages = (internalPages > purgeable ? internalPages - purgeable : 0)
            + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        var swap = xsw_usage()
        var level: Int32 = 0
        return MemoryUsage(used: pages * UInt64(sysconf(_SC_PAGESIZE)), total: ProcessInfo.processInfo.physicalMemory,
                           swap: read("vm.swapusage", into: &swap) ? swap.xsu_used : 0,
                           pressure: read("kern.memorystatus_vm_pressure_level", into: &level) ? MemoryPressure(rawValue: Int(level)) : nil)
    }

    /// `if_indextoname` đọc lại cả bảng cổng mạng mỗi lần gọi, tốn hơn mọi phép đo khác cộng lại. Số thứ tự của một cổng
    /// không đổi cho tới khi khởi động lại máy nên chỉ cần hỏi một lần.
    private static let ethernetPorts = OSAllocatedUnfairLock(initialState: [UInt16: Bool]())

    private static func isEthernet(_ index: UInt16) -> Bool {
        if let known = ethernetPorts.withLock({ $0[index] }) { return known }
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard if_indextoname(UInt32(index), &name) != nil else { return false }
        let ethernet = name[0] == 101 && name[1] == 110 // "en"
        ethernetPorts.withLock { $0[index] = ethernet }
        return ethernet
    }

    /// Chỉ cộng các cổng `en*` (Wi-Fi, Ethernet, chia sẻ qua USB): lưu lượng VPN đi qua chính các cổng này nên cộng thêm `utun*` sẽ thành hai lần.
    public static func network() -> NetworkCounters? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        length += length / 4 // cổng mạng mới có thể xuất hiện giữa hai lần gọi
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }
        var total = NetworkCounters(received: 0, sent: 0)
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if isEthernet(message.ifm_index) {
                        total.received += message.ifm_data.ifi_ibytes
                        total.sent += message.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return total
    }

    /// Chỗ trống như Finder báo (gồm phần macOS tự dọn được). Có thể mất hàng chục ms: gọi ngoài luồng chính.
    public static func disk() -> DiskUsage? {
        guard let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
            let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity else { return nil }
        return DiskUsage(free: free, total: Int64(total))
    }

    /// `nil` trên máy không có pin.
    public static func battery() -> BatteryStatus? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let item = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  item[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = item[kIOPSCurrentCapacityKey] as? Int, let maximum = item[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            let charging = item[kIOPSIsChargingKey] as? Bool ?? false
            let minutes = item[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
            return BatteryStatus(fraction: Double(current) / Double(maximum), isCharging: charging,
                                 onAC: item[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                                 minutesRemaining: minutes.flatMap { $0 > 0 ? $0 : nil })
        }
        return nil
    }

    private static func read<T>(_ name: String, into value: inout T) -> Bool {
        var size = MemoryLayout<T>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0
    }
}
