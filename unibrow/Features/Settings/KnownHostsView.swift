import SwiftUI

/// Settings → Terminal → Known Hosts: the SSH host keys this iPhone has
/// trusted, one per address and port. Forgetting one makes the next
/// connection ask again, as if it were the first time.
struct KnownHostsView: View {
    @EnvironmentObject private var machinesStore: MachinesStore
    @State private var hosts: [SSHKnownHost] = []
    @State private var confirmingForgetAll = false

    var body: some View {
        List {
            if !hosts.isEmpty {
                Section {
                    ForEach(hosts) { host in
                        NavigationLink {
                            KnownHostDetailView(host: host, machines: machines(using: host)) {
                                forget(host)
                            }
                        } label: {
                            KnownHostRow(host: host, machines: machines(using: host))
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) {
                                forget(host)
                            }
                        }
                        .contextMenu {
                            Button("Copy Fingerprint", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = host.fingerprint
                            }
                            Button("Forget", systemImage: "trash", role: .destructive) {
                                forget(host)
                            }
                        }
                    }
                } footer: {
                    Text("The keys of machines you've trusted. SSH and SFTP check each machine against its key every time they connect. Keys are saved per address, so a machine you've reached by name and by IP has one for each.")
                }

                Section {
                    Button("Forget All Keys", role: .destructive) {
                        confirmingForgetAll = true
                    }
                    .confirmationDialog(
                        "Forget all \(hosts.count) keys?",
                        isPresented: $confirmingForgetAll,
                        titleVisibility: .visible
                    ) {
                        Button("Forget All", role: .destructive) {
                            SSHKnownHostsStore.removeAll()
                            reload()
                        }
                    } message: {
                        Text("Each machine asks you to trust its key again the next time you connect.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if hosts.isEmpty {
                ContentUnavailableView(
                    "No Known Hosts",
                    systemImage: "key",
                    description: Text("A machine's key shows here once you trust it the first time you connect.")
                )
            }
        }
        .navigationTitle("Known Hosts")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
    }

    /// Machines that connect to this address and port over SSH.
    private func machines(using host: SSHKnownHost) -> [Machine] {
        machinesStore.machines.filter { machine in
            guard let ssh = machine.ssh, ssh.port == host.port else { return false }
            return machine.allAddresses.contains { $0.lowercased() == host.host }
        }
    }

    private func forget(_ host: SSHKnownHost) {
        SSHKnownHostsStore.forget(host: host.host, port: host.port)
        reload()
    }

    private func reload() {
        hosts = SSHKnownHostsStore.all()
    }
}

private struct KnownHostRow: View {
    let host: SSHKnownHost
    let machines: [Machine]

    var body: some View {
        MachineRowLabel(
            icon: machines.first?.displayIcon ?? .symbol(name: "key.fill", color: .gray),
            name: host.address,
            address: host.fingerprint
        ) {
            CapsuleTag(text: host.keyTypeName)
            if machines.isEmpty {
                CapsuleTag(text: "No Machine")
            } else {
                ForEach(machines) { machine in
                    CapsuleTag(text: machine.name)
                }
            }
        }
    }
}

/// One key: its fingerprint, how to check it on the machine, and Forget.
private struct KnownHostDetailView: View {
    let host: SSHKnownHost
    let machines: [Machine]
    let forget: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmingForget = false

    var body: some View {
        List {
            Section {
                LabeledContent("Address", value: host.host)
                LabeledContent("Port", value: String(host.port))
                LabeledContent("Used By") {
                    Text(machines.isEmpty ? "No machine" : machines.map(\.name).joined(separator: ", "))
                }
            }

            Section {
                LabeledContent("Type", value: host.keyType)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fingerprint")
                    Text(host.fingerprint)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Button("Copy Fingerprint", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = host.fingerprint
                }
            } header: {
                Text("Key")
            } footer: {
                Text("To check it, run this on the machine and compare the SHA256 part:\n\(host.checkCommand)")
            }

            Section {
                Button("Forget Key", role: .destructive) {
                    confirmingForget = true
                }
                .confirmationDialog(
                    "Forget the key for \(host.address)?",
                    isPresented: $confirmingForget,
                    titleVisibility: .visible
                ) {
                    Button("Forget", role: .destructive) {
                        forget()
                        dismiss()
                    }
                } message: {
                    Text("The next time you connect, you're asked to trust its key again.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(host.address)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        KnownHostsView()
            .environmentObject(MachinesStore())
    }
}
