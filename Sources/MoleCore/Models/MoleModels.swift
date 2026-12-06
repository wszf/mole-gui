import Foundation

// MARK: - Risk & Safety Levels

public enum RiskLevel: String, Sendable, Codable, Hashable, CaseIterable {
    case safe
    case review
    case caution

    public var displayName: String {
        switch self {
        case .safe: return "安全"
        case .review: return "建议确认"
        case .caution: return "谨慎"
        }
    }

    public static func fromMoleDebug(_ raw: String) -> RiskLevel {
        let upper = raw.uppercased()
        if upper.contains("HIGH") {
            return .caution
        } else if upper.contains("MEDIUM") {
            return .review
        }
        return .safe
    }
}

public enum PathSafety: Sendable {
    /// `/Volumes/*` is strictly read-only in MoleGUI.
    public static func isExternalVolume(_ path: String) -> Bool {
        let normalized = (path as NSString).standardizingPath
        return normalized == "/Volumes" || normalized.hasPrefix("/Volumes/")
    }

    /// Rejects any destructive invocation that passes `--external` or targets `/Volumes`.
    public static func validateArguments(_ arguments: [String]) -> Bool {
        for arg in arguments {
            if arg == "--external" || arg.hasPrefix("--external=") {
                return false
            }
            if isExternalVolume(arg) {
                // Only `analyze` is allowed to read `/Volumes/*`.
                if arguments.first != "analyze" {
                    return false
                }
            }
        }
        return true
    }
}

// MARK: - Status JSON Models

public struct StatusSnapshot: Sendable, Codable, Equatable {
    public let collectedAt: String
    public let host: String
    public let platform: String
    public let uptime: String
    public let uptimeSeconds: Int64
    public let procs: Int
    public let hardware: HardwareInfo
    public let healthScore: Int
    public let healthScoreMsg: String
    public let cpu: CPUInfo
    public let gpu: [GPUInfo]
    public let memory: MemoryInfo
    public let disks: [DiskInfo]
    public let trashSize: Int64
    public let trashApprox: Bool
    public let diskIO: DiskIOInfo
    public let network: [NetworkInterfaceInfo]
    public let networkHistory: NetworkHistoryInfo?
    public let proxy: ProxyInfo?
    public let batteries: [BatteryInfo]
    public let thermal: ThermalInfo?
    public let topProcesses: [TopProcessInfo]
    public let zombieCount: Int

    public var primaryDisk: DiskInfo? {
        disks.first(where: { $0.mount == "/" }) ?? disks.first(where: { !$0.external }) ?? disks.first
    }

    enum CodingKeys: String, CodingKey {
        case collectedAt = "collected_at"
        case host, platform, uptime
        case uptimeSeconds = "uptime_seconds"
        case procs, hardware
        case healthScore = "health_score"
        case healthScoreMsg = "health_score_msg"
        case cpu, gpu, memory, disks
        case trashSize = "trash_size"
        case trashApprox = "trash_approx"
        case diskIO = "disk_io"
        case network
        case networkHistory = "network_history"
        case proxy, batteries, thermal
        case topProcesses = "top_processes"
        case zombieCount = "zombie_count"
    }

    public init(
        collectedAt: String = "",
        host: String = "",
        platform: String = "",
        uptime: String = "",
        uptimeSeconds: Int64 = 0,
        procs: Int = 0,
        hardware: HardwareInfo = .init(),
        healthScore: Int = 0,
        healthScoreMsg: String = "",
        cpu: CPUInfo = .init(),
        gpu: [GPUInfo] = [],
        memory: MemoryInfo = .init(),
        disks: [DiskInfo] = [],
        trashSize: Int64 = 0,
        trashApprox: Bool = false,
        diskIO: DiskIOInfo = .init(),
        network: [NetworkInterfaceInfo] = [],
        networkHistory: NetworkHistoryInfo? = nil,
        proxy: ProxyInfo? = nil,
        batteries: [BatteryInfo] = [],
        thermal: ThermalInfo? = nil,
        topProcesses: [TopProcessInfo] = [],
        zombieCount: Int = 0
    ) {
        self.collectedAt = collectedAt
        self.host = host
        self.platform = platform
        self.uptime = uptime
        self.uptimeSeconds = uptimeSeconds
        self.procs = procs
        self.hardware = hardware
        self.healthScore = healthScore
        self.healthScoreMsg = healthScoreMsg
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.disks = disks
        self.trashSize = trashSize
        self.trashApprox = trashApprox
        self.diskIO = diskIO
        self.network = network
        self.networkHistory = networkHistory
        self.proxy = proxy
        self.batteries = batteries
        self.thermal = thermal
        self.topProcesses = topProcesses
        self.zombieCount = zombieCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        collectedAt = try c.decodeIfPresent(String.self, forKey: .collectedAt) ?? ""
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? ""
        uptime = try c.decodeIfPresent(String.self, forKey: .uptime) ?? ""
        uptimeSeconds = try c.decodeIfPresent(Int64.self, forKey: .uptimeSeconds) ?? 0
        procs = try c.decodeIfPresent(Int.self, forKey: .procs) ?? 0
        hardware = try c.decodeIfPresent(HardwareInfo.self, forKey: .hardware) ?? .init()
        healthScore = try c.decodeIfPresent(Int.self, forKey: .healthScore) ?? 0
        healthScoreMsg = try c.decodeIfPresent(String.self, forKey: .healthScoreMsg) ?? ""
        cpu = try c.decodeIfPresent(CPUInfo.self, forKey: .cpu) ?? .init()
        gpu = try c.decodeIfPresent([GPUInfo].self, forKey: .gpu) ?? []
        memory = try c.decodeIfPresent(MemoryInfo.self, forKey: .memory) ?? .init()
        disks = try c.decodeIfPresent([DiskInfo].self, forKey: .disks) ?? []
        trashSize = try c.decodeIfPresent(Int64.self, forKey: .trashSize) ?? 0
        trashApprox = try c.decodeIfPresent(Bool.self, forKey: .trashApprox) ?? false
        diskIO = try c.decodeIfPresent(DiskIOInfo.self, forKey: .diskIO) ?? .init()
        network = try c.decodeIfPresent([NetworkInterfaceInfo].self, forKey: .network) ?? []
        networkHistory = try c.decodeIfPresent(NetworkHistoryInfo.self, forKey: .networkHistory)
        proxy = try c.decodeIfPresent(ProxyInfo.self, forKey: .proxy)
        batteries = try c.decodeIfPresent([BatteryInfo].self, forKey: .batteries) ?? []
        thermal = try c.decodeIfPresent(ThermalInfo.self, forKey: .thermal)
        topProcesses = try c.decodeIfPresent([TopProcessInfo].self, forKey: .topProcesses) ?? []
        zombieCount = try c.decodeIfPresent(Int.self, forKey: .zombieCount) ?? 0
    }
}

public struct HardwareInfo: Sendable, Codable, Equatable {
    public let model: String
    public let cpuModel: String
    public let totalRAM: String
    public let diskSize: String
    public let osVersion: String
    public let refreshRate: String

    enum CodingKeys: String, CodingKey {
        case model
        case cpuModel = "cpu_model"
        case totalRAM = "total_ram"
        case diskSize = "disk_size"
        case osVersion = "os_version"
        case refreshRate = "refresh_rate"
    }

    public init(
        model: String = "",
        cpuModel: String = "",
        totalRAM: String = "",
        diskSize: String = "",
        osVersion: String = "",
        refreshRate: String = ""
    ) {
        self.model = model
        self.cpuModel = cpuModel
        self.totalRAM = totalRAM
        self.diskSize = diskSize
        self.osVersion = osVersion
        self.refreshRate = refreshRate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        cpuModel = try c.decodeIfPresent(String.self, forKey: .cpuModel) ?? ""
        totalRAM = try c.decodeIfPresent(String.self, forKey: .totalRAM) ?? ""
        diskSize = try c.decodeIfPresent(String.self, forKey: .diskSize) ?? ""
        osVersion = try c.decodeIfPresent(String.self, forKey: .osVersion) ?? ""
        refreshRate = try c.decodeIfPresent(String.self, forKey: .refreshRate) ?? ""
    }
}

public struct CPUInfo: Sendable, Codable, Equatable {
    public let usage: Double
    public let perCore: [Double]
    public let perCoreEstimated: Bool
    public let load1: Double
    public let load5: Double
    public let load15: Double
    public let coreCount: Int
    public let logicalCPU: Int
    public let pCoreCount: Int
    public let eCoreCount: Int

    enum CodingKeys: String, CodingKey {
        case usage
        case perCore = "per_core"
        case perCoreEstimated = "per_core_estimated"
        case load1, load5, load15
        case coreCount = "core_count"
        case logicalCPU = "logical_cpu"
        case pCoreCount = "p_core_count"
        case eCoreCount = "e_core_count"
    }

    public init(
        usage: Double = 0,
        perCore: [Double] = [],
        perCoreEstimated: Bool = false,
        load1: Double = 0,
        load5: Double = 0,
        load15: Double = 0,
        coreCount: Int = 0,
        logicalCPU: Int = 0,
        pCoreCount: Int = 0,
        eCoreCount: Int = 0
    ) {
        self.usage = usage
        self.perCore = perCore
        self.perCoreEstimated = perCoreEstimated
        self.load1 = load1
        self.load5 = load5
        self.load15 = load15
        self.coreCount = coreCount
        self.logicalCPU = logicalCPU
        self.pCoreCount = pCoreCount
        self.eCoreCount = eCoreCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usage = try c.decodeIfPresent(Double.self, forKey: .usage) ?? 0
        perCore = try c.decodeIfPresent([Double].self, forKey: .perCore) ?? []
        perCoreEstimated = try c.decodeIfPresent(Bool.self, forKey: .perCoreEstimated) ?? false
        load1 = try c.decodeIfPresent(Double.self, forKey: .load1) ?? 0
        load5 = try c.decodeIfPresent(Double.self, forKey: .load5) ?? 0
        load15 = try c.decodeIfPresent(Double.self, forKey: .load15) ?? 0
        coreCount = try c.decodeIfPresent(Int.self, forKey: .coreCount) ?? 0
        logicalCPU = try c.decodeIfPresent(Int.self, forKey: .logicalCPU) ?? 0
        pCoreCount = try c.decodeIfPresent(Int.self, forKey: .pCoreCount) ?? 0
        eCoreCount = try c.decodeIfPresent(Int.self, forKey: .eCoreCount) ?? 0
    }
}

public struct GPUInfo: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(name)-\(coreCount)" }
    public let name: String
    public let usage: Double
    public let memoryUsed: Int64
    public let memoryTotal: Int64
    public let coreCount: Int
    public let note: String

    enum CodingKeys: String, CodingKey {
        case name, usage
        case memoryUsed = "memory_used"
        case memoryTotal = "memory_total"
        case coreCount = "core_count"
        case note
    }

    public init(name: String = "", usage: Double = -1, memoryUsed: Int64 = 0, memoryTotal: Int64 = 0, coreCount: Int = 0, note: String = "") {
        self.name = name
        self.usage = usage
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.coreCount = coreCount
        self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        usage = try c.decodeIfPresent(Double.self, forKey: .usage) ?? -1
        memoryUsed = try c.decodeIfPresent(Int64.self, forKey: .memoryUsed) ?? 0
        memoryTotal = try c.decodeIfPresent(Int64.self, forKey: .memoryTotal) ?? 0
        coreCount = try c.decodeIfPresent(Int.self, forKey: .coreCount) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

public struct MemoryInfo: Sendable, Codable, Equatable {
    public let used: Int64
    public let total: Int64
    public let available: Int64
    public let usedPercent: Double
    public let swapUsed: Int64
    public let swapTotal: Int64
    public let cached: Int64
    public let pressure: String

    enum CodingKeys: String, CodingKey {
        case used, total, available
        case usedPercent = "used_percent"
        case swapUsed = "swap_used"
        case swapTotal = "swap_total"
        case cached, pressure
    }

    public init(used: Int64 = 0, total: Int64 = 0, available: Int64 = 0, usedPercent: Double = 0, swapUsed: Int64 = 0, swapTotal: Int64 = 0, cached: Int64 = 0, pressure: String = "") {
        self.used = used
        self.total = total
        self.available = available
        self.usedPercent = usedPercent
        self.swapUsed = swapUsed
        self.swapTotal = swapTotal
        self.cached = cached
        self.pressure = pressure
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        used = try c.decodeIfPresent(Int64.self, forKey: .used) ?? 0
        total = try c.decodeIfPresent(Int64.self, forKey: .total) ?? 0
        available = try c.decodeIfPresent(Int64.self, forKey: .available) ?? 0
        usedPercent = try c.decodeIfPresent(Double.self, forKey: .usedPercent) ?? 0
        swapUsed = try c.decodeIfPresent(Int64.self, forKey: .swapUsed) ?? 0
        swapTotal = try c.decodeIfPresent(Int64.self, forKey: .swapTotal) ?? 0
        cached = try c.decodeIfPresent(Int64.self, forKey: .cached) ?? 0
        pressure = try c.decodeIfPresent(String.self, forKey: .pressure) ?? ""
    }
}

public struct DiskInfo: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(mount)-\(device)" }
    public let mount: String
    public let device: String
    public let used: Int64
    public let total: Int64
    public let usedPercent: Double
    public let fstype: String
    public let external: Bool
    public let smartStatus: String
    public let purgeable: Int64?

    public var free: Int64 {
        max(0, total - used)
    }

    public var isReadOnlyExternal: Bool {
        external || PathSafety.isExternalVolume(mount)
    }

    enum CodingKeys: String, CodingKey {
        case mount, device, used, total
        case usedPercent = "used_percent"
        case fstype, external
        case smartStatus = "smart_status"
        case purgeable
    }

    public init(mount: String = "/", device: String = "", used: Int64 = 0, total: Int64 = 0, usedPercent: Double = 0, fstype: String = "apfs", external: Bool = false, smartStatus: String = "", purgeable: Int64? = nil) {
        self.mount = mount
        self.device = device
        self.used = used
        self.total = total
        self.usedPercent = usedPercent
        self.fstype = fstype
        self.external = external
        self.smartStatus = smartStatus
        self.purgeable = purgeable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mount = try c.decodeIfPresent(String.self, forKey: .mount) ?? "/"
        device = try c.decodeIfPresent(String.self, forKey: .device) ?? ""
        used = try c.decodeIfPresent(Int64.self, forKey: .used) ?? 0
        total = try c.decodeIfPresent(Int64.self, forKey: .total) ?? 0
        usedPercent = try c.decodeIfPresent(Double.self, forKey: .usedPercent) ?? 0
        fstype = try c.decodeIfPresent(String.self, forKey: .fstype) ?? ""
        external = try c.decodeIfPresent(Bool.self, forKey: .external) ?? false
        smartStatus = try c.decodeIfPresent(String.self, forKey: .smartStatus) ?? ""
        purgeable = try c.decodeIfPresent(Int64.self, forKey: .purgeable)
    }
}

public struct DiskIOInfo: Sendable, Codable, Equatable {
    public let readRate: Double
    public let writeRate: Double

    enum CodingKeys: String, CodingKey {
        case readRate = "read_rate"
        case writeRate = "write_rate"
    }

    public init(readRate: Double = 0, writeRate: Double = 0) {
        self.readRate = readRate
        self.writeRate = writeRate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readRate = try c.decodeIfPresent(Double.self, forKey: .readRate) ?? 0
        writeRate = try c.decodeIfPresent(Double.self, forKey: .writeRate) ?? 0
    }
}

public struct NetworkInterfaceInfo: Sendable, Codable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let rxRateMBs: Double
    public let txRateMBs: Double
    public let ip: String

    enum CodingKeys: String, CodingKey {
        case name
        case rxRateMBs = "rx_rate_mbs"
        case txRateMBs = "tx_rate_mbs"
        case ip
    }

    public init(name: String = "", rxRateMBs: Double = 0, txRateMBs: Double = 0, ip: String = "") {
        self.name = name
        self.rxRateMBs = rxRateMBs
        self.txRateMBs = txRateMBs
        self.ip = ip
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        rxRateMBs = try c.decodeIfPresent(Double.self, forKey: .rxRateMBs) ?? 0
        txRateMBs = try c.decodeIfPresent(Double.self, forKey: .txRateMBs) ?? 0
        ip = try c.decodeIfPresent(String.self, forKey: .ip) ?? ""
    }
}

public struct NetworkHistoryInfo: Sendable, Codable, Equatable {
    public let rxHistory: [Double]
    public let txHistory: [Double]

    enum CodingKeys: String, CodingKey {
        case rxHistory = "rx_history"
        case txHistory = "tx_history"
    }

    public init(rxHistory: [Double] = [], txHistory: [Double] = []) {
        self.rxHistory = rxHistory
        self.txHistory = txHistory
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rxHistory = try c.decodeIfPresent([Double].self, forKey: .rxHistory) ?? []
        txHistory = try c.decodeIfPresent([Double].self, forKey: .txHistory) ?? []
    }
}

public struct ProxyInfo: Sendable, Codable, Equatable {
    public let enabled: Bool
    public let type: String
    public let host: String

    public init(enabled: Bool = false, type: String = "", host: String = "") {
        self.enabled = enabled
        self.type = type
        self.host = host
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
    }
}

public struct BatteryInfo: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(status)-\(cycleCount)" }
    public let percent: Double
    public let status: String
    public let timeLeft: String
    public let health: String
    public let cycleCount: Int
    public let capacity: Double

    enum CodingKeys: String, CodingKey {
        case percent, status
        case timeLeft = "time_left"
        case health
        case cycleCount = "cycle_count"
        case capacity
    }

    public init(percent: Double = 0, status: String = "", timeLeft: String = "", health: String = "", cycleCount: Int = 0, capacity: Double = 0) {
        self.percent = percent
        self.status = status
        self.timeLeft = timeLeft
        self.health = health
        self.cycleCount = cycleCount
        self.capacity = capacity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        percent = try c.decodeIfPresent(Double.self, forKey: .percent) ?? 0
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        timeLeft = try c.decodeIfPresent(String.self, forKey: .timeLeft) ?? ""
        health = try c.decodeIfPresent(String.self, forKey: .health) ?? ""
        cycleCount = try c.decodeIfPresent(Int.self, forKey: .cycleCount) ?? 0
        capacity = try c.decodeIfPresent(Double.self, forKey: .capacity) ?? 0
    }
}

public struct ThermalInfo: Sendable, Codable, Equatable {
    public let cpuTemp: Double
    public let gpuTemp: Double
    public let batteryTemp: Double
    public let fanSpeed: Int
    public let fanCount: Int
    public let systemPower: Double
    public let adapterPower: Double
    public let batteryPower: Double

    enum CodingKeys: String, CodingKey {
        case cpuTemp = "cpu_temp"
        case gpuTemp = "gpu_temp"
        case batteryTemp = "battery_temp"
        case fanSpeed = "fan_speed"
        case fanCount = "fan_count"
        case systemPower = "system_power"
        case adapterPower = "adapter_power"
        case batteryPower = "battery_power"
    }

    public init(cpuTemp: Double = 0, gpuTemp: Double = 0, batteryTemp: Double = 0, fanSpeed: Int = 0, fanCount: Int = 0, systemPower: Double = 0, adapterPower: Double = 0, batteryPower: Double = 0) {
        self.cpuTemp = cpuTemp
        self.gpuTemp = gpuTemp
        self.batteryTemp = batteryTemp
        self.fanSpeed = fanSpeed
        self.fanCount = fanCount
        self.systemPower = systemPower
        self.adapterPower = adapterPower
        self.batteryPower = batteryPower
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cpuTemp = try c.decodeIfPresent(Double.self, forKey: .cpuTemp) ?? 0
        gpuTemp = try c.decodeIfPresent(Double.self, forKey: .gpuTemp) ?? 0
        batteryTemp = try c.decodeIfPresent(Double.self, forKey: .batteryTemp) ?? 0
        fanSpeed = try c.decodeIfPresent(Int.self, forKey: .fanSpeed) ?? 0
        fanCount = try c.decodeIfPresent(Int.self, forKey: .fanCount) ?? 0
        systemPower = try c.decodeIfPresent(Double.self, forKey: .systemPower) ?? 0
        adapterPower = try c.decodeIfPresent(Double.self, forKey: .adapterPower) ?? 0
        batteryPower = try c.decodeIfPresent(Double.self, forKey: .batteryPower) ?? 0
    }
}

public struct TopProcessInfo: Sendable, Codable, Equatable, Identifiable {
    public var id: Int { pid }
    public let pid: Int
    public let name: String
    public let command: String
    public let cpu: Double
    public let memory: Double
    public let memoryBytes: Int64

    enum CodingKeys: String, CodingKey {
        case pid, name, command, cpu, memory
        case memoryBytes = "memory_bytes"
    }

    public init(pid: Int = 0, name: String = "", command: String = "", cpu: Double = 0, memory: Double = 0, memoryBytes: Int64 = 0) {
        self.pid = pid
        self.name = name
        self.command = command
        self.cpu = cpu
        self.memory = memory
        self.memoryBytes = memoryBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pid = try c.decodeIfPresent(Int.self, forKey: .pid) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        cpu = try c.decodeIfPresent(Double.self, forKey: .cpu) ?? 0
        memory = try c.decodeIfPresent(Double.self, forKey: .memory) ?? 0
        memoryBytes = try c.decodeIfPresent(Int64.self, forKey: .memoryBytes) ?? 0
    }
}

// MARK: - Analyze JSON Models

public enum ScanStatus: String, Sendable, Codable, Equatable {
    case complete
    case partial
    case unavailable

    public var displayName: String {
        switch self {
        case .complete: return "完整测量"
        case .partial: return "部分测量"
        case .unavailable: return "无法测量"
        }
    }
}

public struct AnalyzeEntry: Sendable, Codable, Equatable, Identifiable {
    public var id: String { isAggregate ? "__aggregate__|\(name)" : "\(path)|\(name)" }
    public let scanStatus: ScanStatus
    public let name: String
    public let path: String
    /// Primary byte size (physical allocated size from native scanner, or `size` from `mo analyze --json`).
    public let size: Int64
    /// Logical/apparent byte size when produced by the native scanner.
    public let apparentSize: Int64?
    /// Regular file count when produced by the native scanner.
    public let fileCount: Int64?
    public let isDir: Bool
    public let insight: Bool
    public let cleanable: Bool
    public let isAggregate: Bool
    /// Optional precomputed display-only category (e.g., incorporating direct-child `.git` hints from native scans).
    public let category: DiskItemCategory?

    public var isExternalVolume: Bool {
        PathSafety.isExternalVolume(path)
    }

    /// Display-only category for UI badges, legend, filtering, and category coloring.
    public var resolvedCategory: DiskItemCategory {
        DiskItemClassifier.classify(entry: self)
    }

    public func metricValue(for mode: DiskMeasureMode) -> Int64 {
        switch mode {
        case .allocated:
            return size
        case .apparent:
            return apparentSize ?? size
        case .fileCount:
            return fileCount ?? (isDir ? 0 : 1)
        }
    }

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case name, path, size
        case apparentSize = "apparent_size"
        case fileCount = "file_count"
        case isDir = "is_dir"
        case insight, cleanable
        case isAggregate = "is_aggregate"
        case category
    }

    public init(
        scanStatus: ScanStatus,
        name: String,
        path: String,
        size: Int64,
        isDir: Bool,
        insight: Bool = false,
        cleanable: Bool = false,
        isAggregate: Bool = false,
        apparentSize: Int64? = nil,
        fileCount: Int64? = nil,
        category: DiskItemCategory? = nil
    ) {
        self.scanStatus = scanStatus
        self.name = name
        self.path = path
        self.size = size
        self.apparentSize = apparentSize
        self.fileCount = fileCount
        self.isDir = isDir
        self.insight = insight
        self.cleanable = cleanable
        self.isAggregate = isAggregate
        self.category = category
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawStatus = try c.decodeIfPresent(String.self, forKey: .scanStatus) ?? "complete"
        scanStatus = ScanStatus(rawValue: rawStatus) ?? .partial
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        apparentSize = try c.decodeIfPresent(Int64.self, forKey: .apparentSize)
        fileCount = try c.decodeIfPresent(Int64.self, forKey: .fileCount)
        isDir = try c.decodeIfPresent(Bool.self, forKey: .isDir) ?? false
        insight = try c.decodeIfPresent(Bool.self, forKey: .insight) ?? false
        cleanable = try c.decodeIfPresent(Bool.self, forKey: .cleanable) ?? false
        isAggregate = try c.decodeIfPresent(Bool.self, forKey: .isAggregate) ?? false
        category = try c.decodeIfPresent(DiskItemCategory.self, forKey: .category)
    }
}

public struct AnalyzeSnapshot: Sendable, Codable, Equatable {
    public let scanStatus: ScanStatus
    public let path: String
    public let overview: Bool
    public let entries: [AnalyzeEntry]
    public let totalSize: Int64
    public let totalApparentSize: Int64?
    public let totalFileCount: Int64?
    public let unreadablePaths: [UnreadableScanPath]
    public let totalUnreadableCount: Int
    public let skippedCloudCount: Int
    public let isNativeScan: Bool

    public var isExternalVolume: Bool {
        PathSafety.isExternalVolume(path)
    }

    public var hasIncompleteTotal: Bool {
        scanStatus != .complete || totalUnreadableCount > 0 || !unreadablePaths.isEmpty
    }

    public func totalMetricValue(for mode: DiskMeasureMode) -> Int64 {
        switch mode {
        case .allocated:
            return totalSize
        case .apparent:
            return totalApparentSize ?? totalSize
        case .fileCount:
            return totalFileCount ?? entries.reduce(Int64(0)) { $0 + $1.metricValue(for: .fileCount) }
        }
    }

    enum CodingKeys: String, CodingKey {
        case scanStatus = "scan_status"
        case path, overview, entries
        case totalSize = "total_size"
        case totalApparentSize = "total_apparent_size"
        case totalFileCount = "total_file_count"
        case unreadablePaths = "unreadable_paths"
        case totalUnreadableCount = "total_unreadable_count"
        case skippedCloudCount = "skipped_cloud_count"
        case isNativeScan = "is_native_scan"
    }

    public init(
        scanStatus: ScanStatus,
        path: String,
        overview: Bool,
        entries: [AnalyzeEntry],
        totalSize: Int64,
        totalApparentSize: Int64? = nil,
        totalFileCount: Int64? = nil,
        unreadablePaths: [UnreadableScanPath] = [],
        totalUnreadableCount: Int = 0,
        skippedCloudCount: Int = 0,
        isNativeScan: Bool = false
    ) {
        self.scanStatus = scanStatus
        self.path = path
        self.overview = overview
        self.entries = entries
        self.totalSize = totalSize
        self.totalApparentSize = totalApparentSize
        self.totalFileCount = totalFileCount
        self.unreadablePaths = unreadablePaths
        self.totalUnreadableCount = max(totalUnreadableCount, unreadablePaths.count)
        self.skippedCloudCount = skippedCloudCount
        self.isNativeScan = isNativeScan
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawStatus = try c.decodeIfPresent(String.self, forKey: .scanStatus) ?? "complete"
        scanStatus = ScanStatus(rawValue: rawStatus) ?? .partial
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? "/"
        overview = try c.decodeIfPresent(Bool.self, forKey: .overview) ?? false
        entries = try c.decodeIfPresent([AnalyzeEntry].self, forKey: .entries) ?? []
        totalSize = try c.decodeIfPresent(Int64.self, forKey: .totalSize) ?? 0
        totalApparentSize = try c.decodeIfPresent(Int64.self, forKey: .totalApparentSize)
        totalFileCount = try c.decodeIfPresent(Int64.self, forKey: .totalFileCount)
        unreadablePaths = try c.decodeIfPresent([UnreadableScanPath].self, forKey: .unreadablePaths) ?? []
        totalUnreadableCount = try c.decodeIfPresent(Int.self, forKey: .totalUnreadableCount) ?? unreadablePaths.count
        skippedCloudCount = try c.decodeIfPresent(Int.self, forKey: .skippedCloudCount) ?? 0
        isNativeScan = try c.decodeIfPresent(Bool.self, forKey: .isNativeScan) ?? false
    }
}

// MARK: - History JSON Models

public struct HistorySnapshot: Sendable, Codable, Equatable {
    public let logs: HistoryLogPaths
    public let limit: Int
    public let sessions: [HistorySession]
    public let deletions: [HistoryDeletion]

    public init(logs: HistoryLogPaths = .init(), limit: Int = 20, sessions: [HistorySession] = [], deletions: [HistoryDeletion] = []) {
        self.logs = logs
        self.limit = limit
        self.sessions = sessions
        self.deletions = deletions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        logs = try c.decodeIfPresent(HistoryLogPaths.self, forKey: .logs) ?? .init()
        limit = try c.decodeIfPresent(Int.self, forKey: .limit) ?? 20
        sessions = try c.decodeIfPresent([HistorySession].self, forKey: .sessions) ?? []
        deletions = try c.decodeIfPresent([HistoryDeletion].self, forKey: .deletions) ?? []
    }
}

public struct HistoryLogPaths: Sendable, Codable, Equatable {
    public let operations: String
    public let deletions: String

    public init(operations: String = "", deletions: String = "") {
        self.operations = operations
        self.deletions = deletions
    }
}

public struct HistoryActions: Sendable, Codable, Equatable {
    public let removed: Int
    public let trashed: Int
    public let skipped: Int
    public let failed: Int
    public let rebuilt: Int
    public let other: Int

    public init(removed: Int = 0, trashed: Int = 0, skipped: Int = 0, failed: Int = 0, rebuilt: Int = 0, other: Int = 0) {
        self.removed = removed
        self.trashed = trashed
        self.skipped = skipped
        self.failed = failed
        self.rebuilt = rebuilt
        self.other = other
    }
}

public struct HistorySession: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(command)-\(runId)-\(startedAt)-\(items)" }
    public let command: String
    public let runId: String
    public let attribution: String
    public let startedAt: String
    public let endedAt: String
    public let items: Int
    public let size: String
    public let operationCount: Int
    public let failedTasks: Int
    public let actions: HistoryActions

    enum CodingKeys: String, CodingKey {
        case command
        case runId = "run_id"
        case attribution
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case items, size
        case operationCount = "operation_count"
        case failedTasks = "failed_tasks"
        case actions
    }

    public init(command: String, runId: String, attribution: String, startedAt: String, endedAt: String, items: Int, size: String, operationCount: Int, failedTasks: Int, actions: HistoryActions) {
        self.command = command
        self.runId = runId
        self.attribution = attribution
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.items = items
        self.size = size
        self.operationCount = operationCount
        self.failedTasks = failedTasks
        self.actions = actions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        runId = try c.decodeIfPresent(String.self, forKey: .runId) ?? ""
        attribution = try c.decodeIfPresent(String.self, forKey: .attribution) ?? ""
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt) ?? ""
        endedAt = try c.decodeIfPresent(String.self, forKey: .endedAt) ?? ""
        items = try c.decodeIfPresent(Int.self, forKey: .items) ?? 0
        size = try c.decodeIfPresent(String.self, forKey: .size) ?? "0B"
        operationCount = try c.decodeIfPresent(Int.self, forKey: .operationCount) ?? 0
        failedTasks = try c.decodeIfPresent(Int.self, forKey: .failedTasks) ?? 0
        actions = try c.decodeIfPresent(HistoryActions.self, forKey: .actions) ?? .init()
    }
}

public struct HistoryDeletion: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(timestamp)-\(path)-\(action)" }
    public let timestamp: String
    public let command: String
    public let action: String
    public let path: String
    public let size: String
    public let status: String

    public init(timestamp: String = "", command: String = "", action: String = "", path: String = "", size: String = "", status: String = "") {
        self.timestamp = timestamp
        self.command = command
        self.action = action
        self.path = path
        self.size = size
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try c.decodeIfPresent(String.self, forKey: .timestamp) ?? ""
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        action = try c.decodeIfPresent(String.self, forKey: .action) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        size = try c.decodeIfPresent(String.self, forKey: .size) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
    }
}

// MARK: - Uninstall Models

public struct UninstallAppItem: Sendable, Codable, Equatable, Identifiable {
    public var id: String { path }
    public let name: String
    public let bundleId: String
    public let source: String
    public let uninstallName: String
    public let path: String
    public let sizeDisplay: String
    public let sizeBytes: Int64?

    enum CodingKeys: String, CodingKey {
        case name
        case bundleId = "bundle_id"
        case source
        case uninstallName = "uninstall_name"
        case path
        case sizeDisplay = "size"
    }

    public init(name: String, bundleId: String, source: String, uninstallName: String, path: String, sizeDisplay: String, sizeBytes: Int64? = nil) {
        self.name = name
        self.bundleId = bundleId
        self.source = source
        self.uninstallName = uninstallName
        self.path = path
        self.sizeDisplay = sizeDisplay
        self.sizeBytes = sizeBytes ?? ByteSizeParser.parseBytes(sizeDisplay)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        bundleId = try c.decodeIfPresent(String.self, forKey: .bundleId) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "App"
        uninstallName = try c.decodeIfPresent(String.self, forKey: .uninstallName) ?? name
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        sizeDisplay = try c.decodeIfPresent(String.self, forKey: .sizeDisplay) ?? "--"
        sizeBytes = ByteSizeParser.parseBytes(sizeDisplay)
    }
}

public struct UninstallDryRunPreview: Sendable, Equatable {
    public let appNames: [String]
    public let filesToRemove: [String]
    public let warnings: [String]
    public let estimatedSizeText: String?
    public let rawLog: String

    public init(appNames: [String], filesToRemove: [String], warnings: [String], estimatedSizeText: String?, rawLog: String) {
        self.appNames = appNames
        self.filesToRemove = filesToRemove
        self.warnings = warnings
        self.estimatedSizeText = estimatedSizeText
        self.rawLog = rawLog
    }
}

// MARK: - Clean Text Models

public struct CleanCategoryItem: Sendable, Equatable, Identifiable {
    public var id: String { "\(section)|\(name)" }
    public let section: String
    public let name: String
    public let itemCount: Int?
    public let sizeBytes: Int64?
    public let sizeText: String
    public let wouldCleanOnly: Bool
    public let riskLevel: RiskLevel
    public let riskDetail: String?
    public let keptNotes: [String]

    public init(
        section: String,
        name: String,
        itemCount: Int?,
        sizeBytes: Int64?,
        sizeText: String,
        wouldCleanOnly: Bool = false,
        riskLevel: RiskLevel = .safe,
        riskDetail: String? = nil,
        keptNotes: [String] = []
    ) {
        self.section = section
        self.name = name
        self.itemCount = itemCount
        self.sizeBytes = sizeBytes
        self.sizeText = sizeText
        self.wouldCleanOnly = wouldCleanOnly
        self.riskLevel = riskLevel
        self.riskDetail = riskDetail
        self.keptNotes = keptNotes
    }
}

public struct CleanSection: Sendable, Equatable, Identifiable {
    public var id: String { title }
    public let title: String
    public let items: [CleanCategoryItem]
    public let nothingToClean: Bool

    public var totalBytes: Int64 {
        items.compactMap(\.sizeBytes).reduce(0, +)
    }

    public var totalItemCount: Int {
        items.compactMap(\.itemCount).reduce(0, +)
    }

    public init(title: String, items: [CleanCategoryItem], nothingToClean: Bool = false) {
        self.title = title
        self.items = items
        self.nothingToClean = nothingToClean
    }
}

public struct CleanPreviewReport: Sendable, Equatable {
    public let sections: [CleanSection]
    public let notes: [String]
    public let freeSpaceText: String?
    public let whitelistSummary: String?
    public let summaryPotentialBytes: Int64?
    public let summaryHasUnmeasured: Bool
    public let rawLog: String

    public var measuredTotalBytes: Int64 {
        let sum = sections.reduce(Int64(0)) { $0 + $1.totalBytes }
        if sum > 0 { return sum }
        return summaryPotentialBytes ?? 0
    }

    public var hasUnmeasuredItems: Bool {
        summaryHasUnmeasured || sections.contains(where: { $0.items.contains(where: \.wouldCleanOnly) })
    }

    public var totalCategoryCount: Int {
        sections.reduce(0) { $0 + $1.items.count }
    }

    public var totalItemCount: Int {
        sections.reduce(0) { $0 + $1.totalItemCount }
    }

    public init(
        sections: [CleanSection] = [],
        notes: [String] = [],
        freeSpaceText: String? = nil,
        whitelistSummary: String? = nil,
        summaryPotentialBytes: Int64? = nil,
        summaryHasUnmeasured: Bool = false,
        rawLog: String = ""
    ) {
        self.sections = sections
        self.notes = notes
        self.freeSpaceText = freeSpaceText
        self.whitelistSummary = whitelistSummary
        self.summaryPotentialBytes = summaryPotentialBytes
        self.summaryHasUnmeasured = summaryHasUnmeasured
        self.rawLog = rawLog
    }
}

public struct CleanExecutionResult: Sendable, Equatable {
    public let removedBytes: Int64
    public let removedText: String
    public let itemsRemoved: Int?
    public let freeSpaceBefore: Int64?
    public let freeSpaceAfter: Int64?
    public let freeSpaceAfterText: String?
    public let failures: [String]
    public let wasCancelled: Bool
    public let rawLog: String

    public init(
        removedBytes: Int64,
        removedText: String,
        itemsRemoved: Int?,
        freeSpaceBefore: Int64?,
        freeSpaceAfter: Int64?,
        freeSpaceAfterText: String?,
        failures: [String] = [],
        wasCancelled: Bool = false,
        rawLog: String
    ) {
        self.removedBytes = removedBytes
        self.removedText = removedText
        self.itemsRemoved = itemsRemoved
        self.freeSpaceBefore = freeSpaceBefore
        self.freeSpaceAfter = freeSpaceAfter
        self.freeSpaceAfterText = freeSpaceAfterText
        self.failures = failures
        self.wasCancelled = wasCancelled
        self.rawLog = rawLog
    }
}

public struct PurgeExecutionResult: Sendable, Equatable {
    public let removedCount: Int
    public let removedBytes: Int64
    public let removedText: String
    public let freeSpaceBefore: Int64?
    public let freeSpaceAfter: Int64?
    public let freeSpaceAfterText: String?
    public let failures: [String]
    public let wasCancelled: Bool
    public let rawLog: String

    public init(
        removedCount: Int,
        removedBytes: Int64,
        removedText: String,
        freeSpaceBefore: Int64? = nil,
        freeSpaceAfter: Int64? = nil,
        freeSpaceAfterText: String? = nil,
        failures: [String] = [],
        wasCancelled: Bool = false,
        rawLog: String
    ) {
        self.removedCount = max(0, removedCount)
        self.removedBytes = max(0, removedBytes)
        self.removedText = removedText
        self.freeSpaceBefore = freeSpaceBefore
        self.freeSpaceAfter = freeSpaceAfter
        self.freeSpaceAfterText = freeSpaceAfterText
        self.failures = failures
        self.wasCancelled = wasCancelled
        self.rawLog = rawLog
    }
}

// MARK: - Purge Models

public struct PurgeArtifactItem: Sendable, Equatable, Identifiable {
    public var id: String { path }
    public let path: String
    public let sizeText: String
    public let sizeBytes: Int64?
    public let skippedReason: String?

    public var isExternalVolume: Bool {
        PathSafety.isExternalVolume(path)
    }

    public init(path: String, sizeText: String, sizeBytes: Int64?, skippedReason: String? = nil) {
        self.path = path
        self.sizeText = sizeText
        self.sizeBytes = sizeBytes
        self.skippedReason = skippedReason
    }
}

public struct PurgePreviewReport: Sendable, Equatable {
    public let items: [PurgeArtifactItem]
    public let skippedItems: [PurgeArtifactItem]
    public let summarySizeBytes: Int64?
    public let rawLog: String

    public var totalMeasuredBytes: Int64 {
        let sum = items.compactMap(\.sizeBytes).reduce(0, +)
        return sum > 0 ? sum : (summarySizeBytes ?? 0)
    }

    public init(items: [PurgeArtifactItem] = [], skippedItems: [PurgeArtifactItem] = [], summarySizeBytes: Int64? = nil, rawLog: String = "") {
        self.items = items
        self.skippedItems = skippedItems
        self.summarySizeBytes = summarySizeBytes
        self.rawLog = rawLog
    }
}

// MARK: - Installer Models

public struct InstallerFileItem: Sendable, Equatable, Identifiable {
    public var id: String { "\(source)|\(fileName)" }
    public let fileName: String
    public let sizeText: String
    public let sizeBytes: Int64?
    public let source: String
    public let resolvedPath: String?

    public init(fileName: String, sizeText: String, sizeBytes: Int64?, source: String, resolvedPath: String? = nil) {
        self.fileName = fileName
        self.sizeText = sizeText
        self.sizeBytes = sizeBytes
        self.source = source
        self.resolvedPath = resolvedPath
    }
}

public struct InstallerPreviewReport: Sendable, Equatable {
    public let items: [InstallerFileItem]
    public let rawLog: String

    public var totalBytes: Int64 {
        items.compactMap(\.sizeBytes).reduce(0, +)
    }

    public init(items: [InstallerFileItem] = [], rawLog: String = "") {
        self.items = items
        self.rawLog = rawLog
    }
}

// MARK: - Optimize Models

public enum OptimizeTaskState: String, Sendable, Equatable {
    case willApply
    case healthy
    case attention
    case skippedOrUnavailable

    public var label: String {
        switch self {
        case .willApply: return "可执行"
        case .healthy: return "状态良好"
        case .attention: return "需关注"
        case .skippedOrUnavailable: return "已跳过/不可用"
        }
    }
}

public struct OptimizeTaskItem: Sendable, Equatable, Identifiable {
    public var id: String { "\(section)|\(detail)" }
    public let section: String
    public let detail: String
    public let state: OptimizeTaskState

    public init(section: String, detail: String, state: OptimizeTaskState) {
        self.section = section
        self.detail = detail
        self.state = state
    }
}

public struct OptimizePreviewReport: Sendable, Equatable {
    public let systemSummary: String?
    public let diagnosisLines: [String]
    public let tasks: [OptimizeTaskItem]
    public let wouldApplyCount: Int
    public let summaryLine: String?
    public let rawLog: String

    public init(
        systemSummary: String? = nil,
        diagnosisLines: [String] = [],
        tasks: [OptimizeTaskItem] = [],
        wouldApplyCount: Int = 0,
        summaryLine: String? = nil,
        rawLog: String = ""
    ) {
        self.systemSummary = systemSummary
        self.diagnosisLines = diagnosisLines
        self.tasks = tasks
        self.wouldApplyCount = wouldApplyCount
        self.summaryLine = summaryLine
        self.rawLog = rawLog
    }
}
