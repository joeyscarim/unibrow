import SwiftUI

/// Get Info for a machine with SSH: its disks and how full they are, memory,
/// and what it's running on. Opens from a machine's swipe or long-press menu
/// in Files, Terminal and Settings → Machines.
struct MachineInfoView: View {
    let machine: Machine
    @StateObject private var loader: MachineInfoLoader
    @Environment(\.dismiss) private var dismiss

    init(machine: Machine, loader: MachineInfoLoader) {
        self.machine = machine
        _loader = StateObject(wrappedValue: loader)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Machine Info")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .hostKeyTrustAlert(challenge: loader.pendingHostKey) { trusted in
                    loader.resolveHostKey(trusted: trusted)
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { loader.load() }
        .onDisappear { loader.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        if let info = loader.info {
            details(info)
        } else if case .failed(let message) = loader.state {
            ContentUnavailableView {
                Label("Couldn't Get Info", systemImage: "exclamationmark.triangle")
            } description: {
                ErrorMessageText(message)
            } actions: {
                Button("Try Again") { loader.load() }
            }
        } else {
            ProgressView("Connecting to \(machine.name)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Details

    private func details(_ info: MachineInfo) -> some View {
        List {
            header(info)

            if case .failed(let message) = loader.state {
                Section {
                    Label(message.components(separatedBy: "\n\n")[0], systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                if info.disks.isEmpty {
                    Text("No disks found.")
                        .foregroundStyle(.secondary)
                }
                ForEach(info.disks) { disk in
                    UsageRow(
                        title: disk.name,
                        subtitle: diskSubtitle(disk),
                        systemImage: diskSymbol(disk),
                        usage: disk.usage
                    )
                }
            } header: {
                Text("Storage")
            } footer: {
                if info.disks.count > 1 {
                    Text("\(bytes(info.disks.reduce(0) { $0 + $1.usage.available })) free across \(info.disks.count) disks")
                }
            }

            if let memory = info.memory {
                Section {
                    UsageRow(
                        title: "Memory",
                        systemImage: "memorychip",
                        usage: memory,
                        countStyle: .memory
                    )
                }
            }

            Section {
                if let model = info.model {
                    LabeledContent("Model", value: model)
                }
                if let processor = info.processor {
                    LabeledContent("Processor", value: processor)
                }
                if let cores = info.cores {
                    LabeledContent("Cores", value: cores.formatted())
                }
                if let uptime = info.uptime {
                    LabeledContent("Up For", value: Self.duration(uptime))
                }
                if let load = info.loadAverage {
                    LabeledContent("Load Average", value: load.map { $0.formatted(.number.precision(.fractionLength(2))) }.joined(separator: "  "))
                }
                if let hostname = info.hostname {
                    LabeledContent("Hostname", value: hostname)
                }
                if let kernel = info.kernel {
                    LabeledContent("Kernel", value: [info.system, kernel].compactMap { $0 }.joined(separator: " "))
                }
                if let architecture = info.architecture {
                    LabeledContent("Architecture", value: architecture)
                }
            } header: {
                Text("System")
            } footer: {
                if let updated = loader.updated {
                    Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                }
            }
            .textSelection(.enabled)
        }
        .refreshable { await loader.refresh() }
    }

    private func header(_ info: MachineInfo) -> some View {
        Section {
            VStack(spacing: 10) {
                ConnectionIconView(icon: machine.displayIcon, size: 64)
                VStack(spacing: 2) {
                    Text(machine.name)
                        .font(.headline)
                    if let release = info.release ?? info.system {
                        Text(release)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.clear)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) {
                dismiss()
            }
        }
        ToolbarItem(placement: .primaryAction) {
            if loader.isLoading && loader.info != nil {
                ProgressView()
            } else {
                Button {
                    loader.load()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh")
                .disabled(loader.isLoading)
            }
        }
    }

    // MARK: - Formatting

    private func diskSubtitle(_ disk: MachineInfo.Disk) -> String {
        // The device says little when it's just the pool's or a share's name.
        disk.name == disk.filesystem || disk.poolName != nil
            ? disk.mountPoint
            : "\(disk.mountPoint) · \(disk.filesystem)"
    }

    private func diskSymbol(_ disk: MachineInfo.Disk) -> String {
        if disk.mountPoint == "/" { return "internaldrive" }
        // Network mounts: "host:/export" (NFS) or "//host/share" (SMB).
        if disk.filesystem.hasPrefix("//") || disk.filesystem.contains(":/") { return "network" }
        if disk.mountPoint.hasPrefix("/Volumes/") || disk.mountPoint.hasPrefix("/media/") { return "externaldrive" }
        return "internaldrive"
    }

    private func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file))
    }

    /// e.g. "12 days, 4 hours" or "35 minutes".
    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = seconds >= 86_400 ? [.day, .hour] : [.hour, .minute]
        return formatter.string(from: max(seconds, 60)) ?? ""
    }
}

/// A disk or memory: its name, a bar showing how full it is, and how much is
/// used and free. The bar turns orange past 75% and red past 90%.
private struct UsageRow: View {
    let title: String
    var subtitle: String?
    let systemImage: String
    let usage: MachineInfo.Usage
    var countStyle: ByteCountFormatStyle.Style = .file

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)

                Text(usage.fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(color)
            }

            UsageBar(fraction: usage.fraction, color: color)

            HStack {
                Text("\(bytes(usage.used)) used of \(bytes(usage.total))")
                Spacer(minLength: 8)
                Text("\(bytes(usage.available)) free")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(usage.fraction.formatted(.percent.precision(.fractionLength(0)))) full, \(bytes(usage.used)) used of \(bytes(usage.total)), \(bytes(usage.available)) free")
    }

    private var color: Color {
        switch usage.fraction {
        case 0.9...: .red
        case 0.75...: .orange
        default: .accentColor
        }
    }

    private func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: countStyle))
    }
}

/// A rounded capsule filled to `fraction`.
private struct UsageBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.tertiarySystemFill))
                Capsule()
                    .fill(color.gradient)
                    // Always a sliver, so an empty disk still shows a bar.
                    .frame(width: max(proxy.size.width * fraction, 8))
            }
        }
        .frame(height: 8)
        .animation(.snappy, value: fraction)
    }
}

// MARK: - Presenting

extension View {
    /// Shows Get Info for the machine in `machine`, reading it over SSH.
    func machineInfoSheet(for machine: Binding<Machine?>) -> some View {
        modifier(MachineInfoSheet(machine: machine))
    }
}

private struct MachineInfoSheet: ViewModifier {
    @Binding var machine: Machine?
    @EnvironmentObject private var machinesStore: MachinesStore
    @EnvironmentObject private var sshPool: SSHConnectionPool

    func body(content: Content) -> some View {
        content.sheet(item: $machine) { machine in
            if let connection = machine.sshConnection {
                MachineInfoView(
                    machine: machine,
                    loader: MachineInfoLoader(
                        machineName: machine.name,
                        connection: connection,
                        password: machinesStore.password(for: machine, kind: .ssh),
                        pool: sshPool
                    )
                )
            }
        }
    }
}

#if DEBUG
extension MachineInfo {
    static let sample: MachineInfo = {
        let gb: Int64 = 1_000_000_000
        return MachineInfo(
            release: "Ubuntu 24.04.1 LTS",
            system: "Linux",
            kernel: "6.8.0-45-generic",
            architecture: "x86_64",
            hostname: "nas",
            model: "OptiPlex 3070",
            processor: "Intel(R) Core(TM) i5-9500T CPU @ 2.20GHz",
            cores: 6,
            uptime: 1_234_567,
            loadAverage: [0.42, 0.38, 0.30],
            memory: .init(total: 16 * gb, used: 5 * gb, available: 11 * gb),
            disks: [
                .init(mountPoint: "/", filesystem: "/dev/nvme0n1p2", usage: .init(total: 490 * gb, used: 123 * gb, available: 343 * gb)),
                .init(mountPoint: "/tank/media", filesystem: "tank/media", usage: .init(total: 10_240 * gb, used: 7_900 * gb, available: 2_340 * gb), poolName: "tank"),
                .init(mountPoint: "/mnt/backup", filesystem: "/dev/sdc1", usage: .init(total: 4_000 * gb, used: 3_820 * gb, available: 180 * gb)),
            ]
        )
    }()
}

#Preview {
    Color.clear
        .sheet(isPresented: .constant(true)) {
            MachineInfoView(
                machine: Machine(name: "Basement NAS", icon: .logo(.linux, color: .yellow), addresses: ["nas.local"]),
                loader: .preview(.sample)
            )
        }
}
#endif
