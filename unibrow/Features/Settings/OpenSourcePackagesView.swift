import SwiftUI

/// Lists the open source packages the app is built with, their versions and
/// licenses, with a link to each project's source.
///
/// Keep in step with `Package.resolved` when adding or updating a package.
struct OpenSourcePackagesView: View {
    var body: some View {
        List {
            Section {
                ForEach(OpenSourcePackage.direct) { PackageRow(package: $0) }
            } header: {
                Text("Used Directly")
            }

            Section {
                ForEach(OpenSourcePackage.supporting) { PackageRow(package: $0) }
            } header: {
                Text("Supporting Packages")
            } footer: {
                Text("Pulled in by the packages above. Tap any package to see its source code and full license.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Open Source Packages")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PackageRow: View {
    let package: OpenSourcePackage

    var body: some View {
        Link(destination: package.url) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    // Explicit colors: inside a Link, .primary and .secondary
                    // are shades of the accent color, not the usual text colors.
                    Text(package.name)
                        .foregroundStyle(Color.primary)

                    if let purpose = package.purpose {
                        Text(purpose)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }

                    Text("\(package.version) · \(package.license)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.secondary)
                }

                Spacer()

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
        }
    }
}

struct OpenSourcePackage: Identifiable {
    let name: String
    let version: String
    let license: String
    var purpose: String? = nil
    let url: URL

    var id: String { name }

    private init(_ name: String, _ version: String, _ license: String, purpose: String? = nil, url: String) {
        self.name = name
        self.version = version
        self.license = license
        self.purpose = purpose
        self.url = URL(string: url)!
    }

    static let direct: [OpenSourcePackage] = [
        .init("AMSMB2", "4.0.3", "LGPL-2.1", purpose: "SMB file sharing (built on libsmb2)",
              url: "https://github.com/amosavian/AMSMB2"),
        .init("VLCKit", "4.0.0-a28", "LGPL-2.1", purpose: "Video playback",
              url: "https://code.videolan.org/videolan/VLCKit"),
        .init("SwiftTerm", "1.99.6", "MIT", purpose: "Terminal emulator",
              url: "https://github.com/migueldeicaza/SwiftTerm"),
        .init("Citadel", "0.12.1", "MIT", purpose: "SSH client",
              url: "https://github.com/orlandos-nl/Citadel"),
        .init("SwiftNIO SSH", "0.3.8", "Apache-2.0", purpose: "SSH protocol",
              url: "https://github.com/Wellz26/swift-nio-ssh"),
        .init("SwiftNIO", "2.106.0", "Apache-2.0", purpose: "Networking",
              url: "https://github.com/apple/swift-nio"),
    ]

    static let supporting: [OpenSourcePackage] = [
        .init("BigInt", "5.7.0", "MIT", url: "https://github.com/attaswift/BigInt"),
        .init("h", "1.0.1", "Apache-2.0", url: "https://github.com/rarestype/h"),
        .init("Swift Argument Parser", "1.8.2", "Apache-2.0", url: "https://github.com/apple/swift-argument-parser"),
        .init("Swift ASN.1", "1.7.6", "Apache-2.0", url: "https://github.com/apple/swift-asn1"),
        .init("Swift Atomics", "1.3.1", "Apache-2.0", url: "https://github.com/apple/swift-atomics"),
        .init("Swift Collections", "1.7.7", "Apache-2.0", url: "https://github.com/apple/swift-collections"),
        .init("Swift Crypto", "3.15.1", "Apache-2.0", url: "https://github.com/apple/swift-crypto"),
        .init("Swift Log", "1.18.0", "Apache-2.0", url: "https://github.com/apple/swift-log"),
        .init("Swift PNG", "4.5.2", "Apache-2.0", url: "https://github.com/tayloraswift/swift-png"),
        .init("Swift System", "1.9.1", "Apache-2.0", url: "https://github.com/apple/swift-system"),
    ]
}
