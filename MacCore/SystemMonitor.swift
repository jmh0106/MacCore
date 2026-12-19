import AppKit
import IOKit.ps
import SystemConfiguration

struct SystemSnapshot {
    var cpu: Double?
    var cpuParts: (user: Double, system: Double, idle: Double)?
    var cpuHistory: [Double] = []
    var appMemory: Int64?
    var wiredMemory: Int64?
    var compressedMemory: Int64?
    var pressure: String?
    var disk: ReportedDiskCapacity?
    var networkName: String?
    var localAddress: String?
    var cycles: Int?
    var capacity: Int?
    var temperature: Double?
    var usedMemory: Int64?
    var totalMemory: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    var download: Double?
    var upload: Double?
    var battery: Int?
    var timeToFullChargeMinutes: Int?
    var onAC = true
    var charging = false
}

final class SystemMonitor {
    private var previousCPU: CPUSample?
    private var previousNetwork: NetworkSample?

    private var history: [Double] = []
    private var lastDetailTime: TimeInterval = -.infinity
    private var details = SystemSnapshot()

    func sample(detailed: Bool = false) -> SystemSnapshot {
        var value = SystemSnapshot()
        if let cpu = cpuSample() {
            value.cpuParts = previousCPU.flatMap { cpu.breakdown(since: $0) }
            if let parts = value.cpuParts {
                let busy = min(1, parts.user + parts.system)
                value.cpu = busy
                history.append(busy)
                if history.count > 45 { history.removeFirst() }
            }
            value.cpuHistory = history
            previousCPU = cpu
        }
        if let network = networkSample() {
            if let previousNetwork, let rates = network.rates(since: previousNetwork) {
                value.download = rates.down
                value.upload = rates.up
            }
            previousNetwork = network
        }
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            var pageSize: vm_size_t = 0
            if host_page_size(host, &pageSize) == KERN_SUCCESS {
                // Active pages include file caches and omit inactive anonymous pages.
                let app = max(0, Int64(vm.internal_page_count) - Int64(vm.purgeable_count)) * Int64(pageSize)
                let wired = Int64(vm.wire_count) * Int64(pageSize)
                let compressed = Int64(vm.compressor_page_count) * Int64(pageSize)
                value.appMemory = app
                value.wiredMemory = wired
                value.compressedMemory = compressed
                value.usedMemory = min(value.totalMemory, app + wired + compressed)
            }
        }
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
                if let current = details[kIOPSCurrentCapacityKey] as? Int,
                   let maximum = details[kIOPSMaxCapacityKey] as? Int, maximum > 0 {
                    value.battery = min(100, max(0, current * 100 / maximum))
                }
                value.onAC = details[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
                value.charging = details[kIOPSIsChargingKey] as? Bool ?? false
                if value.charging, let minutes = details[kIOPSTimeToFullChargeKey] as? Int, minutes >= 0 {
                    value.timeToFullChargeMinutes = minutes
                }
            }
        }
        if detailed {
            var level: Int32 = 0
            var length = MemoryLayout.size(ofValue: level)
            if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, nil, 0) == 0 {
                value.pressure = [1: "정상", 2: "주의", 4: "높음"][level]
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastDetailTime >= 10 {
                lastDetailTime = now
                details = SystemSnapshot()
                loadDetails()
            }
            value.networkName = details.networkName
            value.localAddress = details.localAddress
            value.disk = details.disk
            value.cycles = details.cycles
            value.capacity = details.capacity
            value.temperature = details.temperature
        }
        return value
    }

    private func loadDetails() {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        if let volume = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = volume.volumeTotalCapacity, let available = volume.volumeAvailableCapacityForImportantUsage {
            details.disk = ReportedDiskCapacity(total: Int64(total), available: available)
        }
        if let primary = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let name = primary["PrimaryInterface"] as? String {
            let key = "State:/Network/Interface/\(name)/IPv4" as CFString
            let info = SCDynamicStoreCopyValue(nil, key) as? [String: Any]
            details.localAddress = (info?["Addresses"] as? [String])?.first
            let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
            if let current = interfaces.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }) {
                details.networkName = SCNetworkInterfaceGetLocalizedDisplayName(current) as String?
            }
            if details.networkName == nil { details.networkName = name }
        }
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(battery) }
        func property(_ name: String) -> Any? {
            IORegistryEntryCreateCFProperty(battery, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        let data = property("BatteryData") as? [String: Any]
        details.cycles = property("CycleCount") as? Int
        if let maximum = data?["FullChargeCapacity"] as? Double ?? property("AppleRawMaxCapacity") as? Double,
           let design = data?["DesignCapacity"] as? Double ?? property("DesignCapacity") as? Double,
           maximum > 0, design > 0 {
            details.capacity = Int(min(100, (100 * maximum / design).rounded()))
        }
        if let temperature = property("Temperature") as? Double, (100...9000).contains(temperature) {
            details.temperature = temperature / 100
        }
    }

    private func cpuSample() -> CPUSample? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var load = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUSample(user: load.cpu_ticks.0, system: load.cpu_ticks.1, idle: load.cpu_ticks.2, nice: load.cpu_ticks.3)
    }

    private func networkSample() -> NetworkSample? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var current = first
        var received: UInt64 = 0
        var sent: UInt64 = 0
        var interfaces = Set<String>()
        while let pointer = current {
            let interface = pointer.pointee
            defer { current = interface.ifa_next }
            let name = String(cString: interface.ifa_name)
            // Only physical en interfaces; counting utun as well double-counts VPN traffic.
            guard name.hasPrefix("en"), interface.ifa_flags & UInt32(IFF_UP) != 0,
                  interface.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = interface.ifa_data else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            received += UInt64(stats.ifi_ibytes)
            sent += UInt64(stats.ifi_obytes)
            interfaces.insert(name)
        }
        return NetworkSample(received: received, sent: sent, time: ContinuousTime.now, interfaces: interfaces)
    }
}
