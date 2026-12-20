import Foundation

/// What a machine says about itself over SSH: its OS, hardware, memory and
/// disks. Read by `MachineInfoLoader` with `MachineInfo.script`, a POSIX `sh`
/// script that works on Linux (including Raspberry Pi and most NAS systems)
/// and macOS, and prints each answer under a `@@name` line.
nonisolated struct MachineInfo: Equatable {
    /// e.g. "Ubuntu 24.04.1 LTS" or "macOS 15.2".
    var release: String?
    /// `uname -s`, e.g. "Linux" or "Darwin".
    var system: String?
    var kernel: String?
    var architecture: String?
    var hostname: String?
    /// e.g. "Raspberry Pi 4 Model B Rev 1.4" or "MacBookPro18,3".
    var model: String?
    /// e.g. "Apple M1 Pro" or "Intel(R) Core(TM) i5-8500T CPU @ 2.10GHz".
    var processor: String?
    var cores: Int?
    var uptime: TimeInterval?
    /// 1, 5 and 15 minute load averages.
    var loadAverage: [Double]?
    var memory: Usage?
    var disks: [Disk] = []

    /// How full something is, in bytes.
    struct Usage: Equatable {
        var total: Int64
        var used: Int64
        /// What's left for use. Can be less than `total - used` (blocks a disk
        /// keeps back for root, for example).
        var available: Int64

        /// Used, out of what's used plus what's available, as `df` works it out.
        var fraction: Double {
            let usable = used + available
            return usable > 0 ? min(max(Double(used) / Double(usable), 0), 1) : 0
        }
    }

    struct Disk: Equatable, Identifiable {
        var mountPoint: String
        /// The device or source, e.g. "/dev/sda1" or "nas:/export".
        var filesystem: String
        var usage: Usage
        /// For several ZFS datasets shown as one: their pool, e.g. "tank".
        var poolName: String?

        var id: String { mountPoint }

        /// "System" for the root disk, a ZFS pool's name, or the last part of
        /// where it's mounted, e.g. "volume1" or "Backups".
        var name: String {
            if mountPoint == "/" { return "System" }
            return poolName ?? (mountPoint as NSString).lastPathComponent
        }
    }
}

// MARK: - The script

extension MachineInfo {
    /// Run with `sh`, whatever the login shell is. Each command's errors are
    /// hidden; one a system doesn't have just leaves its section empty.
    static let script = #"""
    s() { printf '\n@@%s\n' "$1"; }
    s system; uname -s
    s kernel; uname -r
    s arch; uname -m
    s hostname; hostname 2>/dev/null || uname -n
    s release
    if [ -r /etc/os-release ]; then (. /etc/os-release; echo "${PRETTY_NAME:-$NAME $VERSION}")
    elif command -v sw_vers >/dev/null 2>&1; then echo "$(sw_vers -productName) $(sw_vers -productVersion)"; fi
    s model
    [ -r /proc/device-tree/model ] && { tr -d '\0' < /proc/device-tree/model; echo; }
    sysctl -n hw.model 2>/dev/null
    cat /sys/devices/virtual/dmi/id/product_name 2>/dev/null
    s cpu
    sysctl -n machdep.cpu.brand_string 2>/dev/null
    grep -m1 -E '^(model name|Hardware)' /proc/cpuinfo 2>/dev/null | cut -d: -f2-
    LC_ALL=C lscpu 2>/dev/null | sed -n 's/^Model name: *//p'
    s cores; getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null
    s uptime
    if [ -r /proc/uptime ]; then cut -d' ' -f1 /proc/uptime
    else b=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/^{ sec = \([0-9]*\).*/\1/p'); [ -n "$b" ] && echo $(( $(date +%s) - b )); fi
    s load
    if [ -r /proc/loadavg ]; then cut -d' ' -f1-3 /proc/loadavg; else sysctl -n vm.loadavg 2>/dev/null | tr -d '{}'; fi
    s memory
    if [ -r /proc/meminfo ]; then grep -E '^(MemTotal|MemAvailable|MemFree|Buffers|Cached):' /proc/meminfo
    else sysctl -n hw.memsize 2>/dev/null; vm_stat 2>/dev/null; fi
    s disks; df -Pk 2>/dev/null
    exit 0
    """#
}

// MARK: - Parsing

extension MachineInfo {
    /// Reads the script's output. Nil if it doesn't look like the script ran
    /// at all (e.g. a Windows server).
    static func parse(_ output: String) -> MachineInfo? {
        let sections = sections(in: output)
        guard sections["system"] != nil || sections["disks"] != nil else { return nil }

        func firstLine(_ key: String) -> String? {
            sections[key]?
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
        }

        var info = MachineInfo()
        info.system = firstLine("system")
        info.kernel = firstLine("kernel")
        info.architecture = firstLine("arch")
        info.hostname = firstLine("hostname")
        info.release = firstLine("release")
        info.model = firstLine("model").flatMap(meaningfulModel)
        info.processor = firstLine("cpu").map(tidyProcessor)
        info.cores = firstLine("cores").flatMap { Int($0) }
        info.uptime = firstLine("uptime").flatMap { TimeInterval($0) }
        info.loadAverage = firstLine("load").map { line in
            line.split(separator: " ").compactMap { Double($0) }
        }.flatMap { $0.isEmpty ? nil : $0 }
        info.memory = sections["memory"].flatMap(parseMemory)
        info.disks = sections["disks"].map(parseDisks) ?? []
        return info
    }

    /// The text under each `@@name` line, by name.
    private static func sections(in output: String) -> [String: String] {
        var sections: [String: String] = [:]
        var current: String?
        var lines: [Substring] = []
        func finish() {
            if let current { sections[current] = lines.joined(separator: "\n") }
        }
        for line in output.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("@@") {
                finish()
                current = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                lines = []
            } else {
                lines.append(line)
            }
        }
        finish()
        return sections
    }

    /// Drops placeholder names some PCs and VMs report.
    private static func meaningfulModel(_ model: String) -> String? {
        let placeholders = ["to be filled by o.e.m.", "system product name", "default string", "none", "not specified"]
        return placeholders.contains(model.lowercased()) ? nil : model
    }

    /// Collapses the extra spaces some CPUs put in their names.
    private static func tidyProcessor(_ name: String) -> String {
        name.split(separator: " ").joined(separator: " ")
    }

    // MARK: Memory

    /// Linux's `/proc/meminfo` lines, or macOS's memory size and `vm_stat`.
    static func parseMemory(_ text: String) -> Usage? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }

        // Linux: "MemTotal:  8000000 kB".
        var meminfo: [String: Int64] = [:]
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let kb = Int64(parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "")
            else { continue }
            meminfo[String(parts[0])] = kb * 1024
        }
        if let total = meminfo["MemTotal"] {
            // Older kernels have no MemAvailable: free plus page cache is close.
            let available = meminfo["MemAvailable"]
                ?? (meminfo["MemFree"] ?? 0) + (meminfo["Buffers"] ?? 0) + (meminfo["Cached"] ?? 0)
            return Usage(total: total, used: max(total - available, 0), available: available)
        }

        // macOS: the size in bytes, then vm_stat's page counts.
        guard let total = lines.first.flatMap({ Int64($0) }) else { return nil }
        var pageSize: Int64 = 4096
        var pages: [String: Int64] = [:]
        for line in lines.dropFirst() {
            if let range = line.range(of: "page size of ") {
                pageSize = Int64(line[range.upperBound...].prefix { $0.isNumber }) ?? pageSize
                continue
            }
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if let count = Int64(value) {
                pages[String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))] = count
            }
        }
        // Like Activity Monitor's Memory Used: app memory, wired and compressed.
        let appPages = pages["Anonymous pages"].map { $0 - (pages["Pages purgeable"] ?? 0) }
            ?? pages["Pages active"] ?? 0
        let usedPages = appPages + (pages["Pages wired down"] ?? 0) + (pages["Pages occupied by compressor"] ?? 0)
        let used = min(max(usedPages * pageSize, 0), total)
        return Usage(total: total, used: used, available: total - used)
    }

    // MARK: Disks

    /// `df -Pk` output, without the system's own mounts (RAM disks, snaps,
    /// containers, macOS's hidden volumes) and with volumes that share one
    /// pool of space shown once.
    static func parseDisks(_ text: String) -> [Disk] {
        let gib: Int64 = 1 << 30
        let rows = text.split(whereSeparator: \.isNewline).dropFirst().compactMap(parseDFLine)
        let real = rows.filter { !isPseudoFilesystem($0.filesystem) && $0.usage.total >= gib }

        // APFS volumes in one container, and ZFS datasets in one pool, all
        // report the same free space. Bind mounts repeat a disk exactly.
        var groups: [[Disk]] = []
        for disk in real {
            if disk.usage.available > 0,
               let index = groups.firstIndex(where: { $0[0].usage.available == disk.usage.available }) {
                groups[index].append(disk)
            } else {
                groups.append([disk])
            }
        }

        let disks = groups.compactMap { group -> Disk? in
            let shown = group.filter { isShownMount($0.mountPoint) }
            guard var disk = shown.min(by: { $0.mountPoint.count < $1.mountPoint.count }) else { return nil }
            guard group.count > 1 else { return disk }

            let totals = Set(group.map(\.usage.total))
            let available = disk.usage.available
            if Set(group.map(\.usage.used)).count == 1 {
                // The same disk mounted more than once.
            } else if totals.count == 1, let total = totals.first {
                // One container: everything but the free space is used.
                disk.usage = Usage(total: total, used: max(total - available, 0), available: available)
            } else {
                // One pool: each dataset's size is its own data plus the free space.
                let used = group.reduce(0) { $0 + $1.usage.used }
                disk.usage = Usage(total: used + available, used: used, available: available)
                if !disk.filesystem.hasPrefix("/"), let pool = disk.filesystem.split(separator: "/").first {
                    disk.poolName = String(pool)
                }
            }
            return disk
        }

        // The system disk first, then the biggest.
        return disks.sorted { a, b in
            if (a.mountPoint == "/") != (b.mountPoint == "/") { return a.mountPoint == "/" }
            return a.usage.total > b.usage.total
        }
    }

    /// One `df -P` line: filesystem, size, used, available, capacity and mount
    /// point. The filesystem and mount point can contain spaces.
    private static func parseDFLine(_ line: Substring) -> Disk? {
        let pattern = #"^(.+?)\s+(\d+)\s+(\d+)\s+(\d+)\s+\d+%\s+(/.*)$"#
        guard let match = try? NSRegularExpression(pattern: pattern)
            .firstMatch(in: String(line), range: NSRange(line.startIndex..., in: line)) else { return nil }
        let string = String(line)
        func group(_ index: Int) -> String {
            Range(match.range(at: index), in: string).map { String(string[$0]) } ?? ""
        }
        guard let blocks = Int64(group(2)), let used = Int64(group(3)), let available = Int64(group(4)) else { return nil }
        return Disk(
            mountPoint: group(5).trimmingCharacters(in: .whitespaces),
            filesystem: group(1),
            usage: Usage(total: blocks * 1024, used: used * 1024, available: available * 1024)
        )
    }

    /// RAM disks, kernel filesystems, container layers and loop devices (snaps, disk images).
    private static func isPseudoFilesystem(_ filesystem: String) -> Bool {
        let names: Set = [
            "tmpfs", "devtmpfs", "udev", "overlay", "overlayfs", "shm", "none", "devfs", "proc",
            "sysfs", "efivarfs", "ramfs", "run", "cgroup", "cgroup2", "rootfs", "squashfs",
        ]
        return names.contains(filesystem)
            || filesystem.hasPrefix("map ")
            || filesystem.hasPrefix("/dev/loop")
    }

    /// Leaves out mounts the system keeps for itself: boot partitions,
    /// container storage, and macOS's hidden volumes, simulator images and
    /// Xcode's folder of paired devices.
    private static func isShownMount(_ mountPoint: String) -> Bool {
        if mountPoint == "/System/Volumes/Data" { return true }
        // Xcode's device service mounts this in a home folder. It's no disk:
        // it reports a made-up 1 TiB with nothing used.
        if mountPoint.hasSuffix("/Library/Developer/CoreDevice/DeviceFS") { return false }
        let hidden = [
            "/boot", "/dev", "/proc", "/sys", "/run", "/snap", "/var/lib/docker", "/var/lib/containers",
            "/System/Volumes", "/System/Developer", "/private/var", "/Library/Developer/CoreSimulator",
            "/Volumes/Recovery",
        ]
        return !hidden.contains { mountPoint == $0 || mountPoint.hasPrefix($0 + "/") }
    }
}
