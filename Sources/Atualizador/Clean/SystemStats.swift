import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Leituras do sistema para o painel: disco, memória, CPU, bateria e dados do Mac.
enum SystemStats {

    // MARK: Disco

    struct Disk: Sendable {
        var total: Int64
        /// Livre de verdade agora
        var free: Int64
        /// Livre contando o que o macOS apaga sozinho quando precisa (caches purgáveis, snapshots)
        var available: Int64
        var used: Int64 { max(total - free, 0) }
        var purgeable: Int64 { max(available - free, 0) }
        var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    }

    static func disk(at path: String = "/") -> Disk? {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity else { return nil }
        let free = Int64(v.volumeAvailableCapacity ?? 0)
        let available = v.volumeAvailableCapacityForImportantUsage ?? free
        return Disk(total: Int64(total), free: free, available: max(available, free))
    }

    // MARK: Memória

    enum Pressure: Sendable { case normal, warning, critical }

    struct Memory: Sendable {
        var total: Int64
        var app: Int64
        var wired: Int64
        var compressed: Int64
        var cached: Int64
        var swapUsed: Int64
        var pressure: Pressure
        var used: Int64 { app + wired + compressed }
        var usedFraction: Double { total > 0 ? min(Double(used) / Double(total), 1) : 0 }
    }

    static func memory() -> Memory? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let page = Int64(vm_kernel_page_size)
        let internalPages = Int64(stats.internal_page_count)
        let purgeable = Int64(stats.purgeable_count)
        let external = Int64(stats.external_page_count)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)

        var level: Int32 = 1
        var levelSize = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0)

        return Memory(
            total: Int64(ProcessInfo.processInfo.physicalMemory),
            app: max(internalPages - purgeable, 0) * page,
            wired: Int64(stats.wire_count) * page,
            compressed: Int64(stats.compressor_page_count) * page,
            cached: (external + purgeable) * page,
            swapUsed: Int64(swap.xsu_used),
            pressure: level >= 4 ? .critical : level >= 2 ? .warning : .normal
        )
    }

    // MARK: CPU

    /// Tempos acumulados da CPU; o uso sai da diferença entre duas leituras.
    struct CPUTicks: Sendable {
        var user: UInt64, system: UInt64, idle: UInt64, nice: UInt64
        var busy: UInt64 { user + system + nice }
        var total: UInt64 { busy + idle }

        /// Fração (0…1) de uso entre `previous` e esta leitura
        func usage(since previous: CPUTicks) -> Double {
            let t = Double(total &- previous.total)
            return t > 0 ? min(max(Double(busy &- previous.busy) / t, 0), 1) : 0
        }
    }

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return CPUTicks(user: UInt64(t.0), system: UInt64(t.1), idle: UInt64(t.2), nice: UInt64(t.3))
    }

    static var loadAverage: Double {
        var load = [Double](repeating: 0, count: 3)
        return getloadavg(&load, 3) > 0 ? load[0] : 0
    }

    // MARK: Bateria

    struct Battery: Sendable {
        var percent: Int
        var isCharging: Bool
        var onAC: Bool
        var cycleCount: Int?
        /// Capacidade atual em relação à de fábrica (0…1)
        var health: Double?
        var minutesRemaining: Int?
    }

    static func battery() -> Battery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            var b = Battery(
                percent: max > 0 ? current * 100 / max : current,
                isCharging: d[kIOPSIsChargingKey] as? Bool ?? false,
                onAC: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue,
                cycleCount: nil, health: nil, minutesRemaining: nil)
            if let mins = d[kIOPSTimeToEmptyKey] as? Int, mins > 0, !b.onAC { b.minutesRemaining = mins }

            // Ciclos e saúde vêm do registro do controlador da bateria
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if service != 0 {
                defer { IOObjectRelease(service) }
                func prop(_ key: String) -> Int? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? Int
                }
                b.cycleCount = prop("CycleCount")
                if let design = prop("DesignCapacity"), design > 0,
                   let raw = prop("AppleRawMaxCapacity") ?? prop("NominalChargeCapacity") {
                    b.health = min(Double(raw) / Double(design), 1)
                }
            }
            return b
        }
        return nil
    }

    // MARK: Este Mac

    struct MachineInfo: Sendable {
        var name: String
        var model: String
        var chip: String
        var cores: Int
        var memory: Int64
        var osVersion: String
    }

    static func machine() -> MachineInfo {
        let p = ProcessInfo.processInfo
        let v = p.operatingSystemVersion
        let model = sysctlString("hw.model") ?? "Mac"
        return MachineInfo(
            name: Host.current().localizedName ?? "Este Mac",
            model: model,
            chip: sysctlString("machdep.cpu.brand_string") ?? model,
            cores: p.activeProcessorCount,
            memory: Int64(p.physicalMemory),
            osVersion: "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
        )
    }

    static var uptime: TimeInterval {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return ProcessInfo.processInfo.systemUptime }
        return Date().timeIntervalSince1970 - Double(boot.tv_sec)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    // MARK: Lixo

    static var trashURL: URL {
        FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? SearchLocations.home.appendingPathComponent(".Trash")
    }

    /// Tamanho do Lixo do usuário (precisa de Acesso Total ao Disco para ler)
    static func trashSize() -> Int64? {
        guard let items = try? FileManager.default.contentsOfDirectory(at: trashURL, includingPropertiesForKeys: nil)
        else { return nil }
        return items.compactMap { LeftoverScanner.allocatedSize($0) }.reduce(0, +)
    }

    /// Esvazia o Lixo pelo Finder (mesmo comportamento do menu do Finder, sem pedir senha extra)
    static func emptyTrash() async throws {
        let source = "tell application \"Finder\" to empty trash"
        let error: String? = await MainActor.run {
            var err: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&err)
            return err.map { ($0[NSAppleScript.errorMessage] as? String) ?? "\($0)" }
        }
        if let error { throw InstallError.commandFailed(error) }
    }
}
