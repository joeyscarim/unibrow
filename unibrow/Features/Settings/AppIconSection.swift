import SwiftUI
import UIKit

/// One choice in the App Icon picker: an icon for each theme, the Cyclops
/// icons, and limited edition extras.
struct AppIconOption: Identifiable {
    let name: String
    /// Asset name suffix: the icon is `AppIcon-<key>` and its picker preview `AppIconPreview-<key>`.
    let key: String
    /// The alternate icon to ask iOS for; nil is the primary icon.
    let alternateIconName: String?
    /// The icon's background is light (white or paper) rather than dark.
    var hasLightBackground = false

    var id: String { key }

    /// A small copy of the icon for the picker (app icon sets can't be loaded as images).
    var previewImageName: String { "AppIconPreview-\(key)" }

    /// One icon per theme.
    static let themed: [AppIconOption] = AppTheme.allCases.map { theme in
        AppIconOption(
            name: theme.name,
            key: theme.name,
            alternateIconName: theme == .classic ? nil : "AppIcon-\(theme.name)",
            hasLightBackground: theme == .classic || theme == .paper
        )
    }

    /// The Cyclops and his variations.
    static let cyclops: [AppIconOption] = [
        AppIconOption(name: "Cyclops", key: "Cyclops", alternateIconName: "AppIcon-Cyclops"),
        AppIconOption(name: "Santaclops", key: "Santaclops", alternateIconName: "AppIcon-Santaclops"),
    ]

    /// Seasonal and one-off extras.
    static let limitedEdition: [AppIconOption] = [
        AppIconOption(name: "Candy Cane", key: "CandyCane", alternateIconName: "AppIcon-CandyCane"),
        AppIconOption(name: "Duobrow", key: "Duobrow", alternateIconName: "AppIcon-Duobrow"),
    ]

    static var all: [AppIconOption] { themed + cyclops + limitedEdition }

    /// The icon the app is using now.
    static var current: AppIconOption? {
        all.first { $0.alternateIconName == UIApplication.shared.alternateIconName }
    }

    /// Switches to this icon if it isn't already in use, for restoring a
    /// backup. Finishes once iOS's "You have changed the icon" alert is
    /// dismissed. Returns whether it changed.
    func apply() async -> Bool {
        guard alternateIconName != UIApplication.shared.alternateIconName,
              UIApplication.shared.supportsAlternateIcons else { return false }
        // As in the picker: never ask iOS for an icon this build doesn't have.
        if let alternateIconName, !AppIconSection.bundledIconNames.contains(alternateIconName) { return false }
        do {
            try await UIApplication.shared.setAlternateIconName(alternateIconName)
            return true
        } catch {
            return false
        }
    }
}

/// The row in Settings that opens the Icon page, showing the current icon.
struct AppIconSettingsRow: View {
    @State private var currentIconName = UIApplication.shared.alternateIconName

    private var currentIcon: String {
        let all = AppIconOption.all
        return all.first { $0.alternateIconName == currentIconName }?.name ?? ""
    }

    var body: some View {
        NavigationLink {
            AppIconSettingsView()
        } label: {
            LabeledContent {
                Text(currentIcon)
            } label: {
                Label("Icon", systemImage: "app.badge")
            }
        }
        // Coming back from the Icon page after changing it.
        .onAppear {
            currentIconName = UIApplication.shared.alternateIconName
        }
    }
}

/// Settings → Icon: the app icon picker.
struct AppIconSettingsView: View {
    var body: some View {
        List {
            AppIconSection()
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Icon")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings → Icon: grids of the logo icons (one per theme, light backgrounds
/// then dark),
/// the Cyclops icons, then the limited edition ones.
/// The icon is picked separately from the theme, since iOS shows an alert on every icon change.
struct AppIconSection: View {
    @State private var currentIconName = UIApplication.shared.alternateIconName
    @State private var errorMessage: String?
    /// One change at a time: a change finishes only once its iOS alert is
    /// dismissed, and another started before then just waits behind it.
    @State private var isChanging = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)

    var body: some View {
        Section {
            iconGrid(AppIconOption.themed.filter(\.hasLightBackground))
        } header: {
            Text("Logo Icons · Light")
        }

        Section {
            iconGrid(AppIconOption.themed.filter { !$0.hasLightBackground })
        } header: {
            Text("Logo Icons · Dark")
        }

        Section {
            iconGrid(AppIconOption.cyclops)
        } header: {
            Text("Cyclops Icons")
        }

        Section {
            iconGrid(AppIconOption.limitedEdition)
        } header: {
            Text("Limited Edition Icons")
        } footer: {
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
            }
        }
        .onAppear {
            currentIconName = UIApplication.shared.alternateIconName
        }
    }

    private func iconGrid(_ options: [AppIconOption]) -> some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(options) { option in
                iconButton(for: option)
            }
        }
        .padding(.vertical, 8)
    }

    private func iconButton(for option: AppIconOption) -> some View {
        let isSelected = option.alternateIconName == currentIconName

        return Button {
            select(option)
        } label: {
            VStack(spacing: 6) {
                Image(option.previewImageName)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    }
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(.tint, lineWidth: 2.5)
                                .padding(-4)
                        }
                    }
                    .frame(maxWidth: 60)

                Text(option.name)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.name) icon")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ option: AppIconOption) {
        let name = option.alternateIconName
        guard !isChanging, name != currentIconName, UIApplication.shared.supportsAlternateIcons else { return }

        // Never ask iOS for an icon this build doesn't have: since iOS 26.1 a
        // bad name can leave icon changes failing until the iPhone restarts.
        if let name, !Self.bundledIconNames.contains(name) {
            errorMessage = "The \(option.name) icon is missing from this build."
            return
        }

        errorMessage = nil
        isChanging = true
        Task {
            defer {
                isChanging = false
                currentIconName = UIApplication.shared.alternateIconName
            }
            do {
                // Finishes once you tap OK on iOS's "You have changed the icon" alert.
                try await UIApplication.shared.setAlternateIconName(name)
            } catch where Self.isStuck(error) {
                errorMessage = "iOS stopped accepting icon changes. Restart your iPhone, then try again."
            } catch {
                errorMessage = "Couldn't change the app icon: \(error.localizedDescription)"
            }
        }
    }

    /// The alternate icons this build includes (Info.plist `CFBundleAlternateIcons`).
    static let bundledIconNames: Set<String> = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any]
        return Set(alternates.map { Array($0.keys) } ?? [])
    }()

    /// "Resource temporarily unavailable" (EAGAIN), possibly wrapped. On iOS 26.1
    /// and later every icon change fails this way once iOS gets into a bad state,
    /// until the device restarts.
    private static func isStuck(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == NSPOSIXErrorDomain, error.code == Int(EAGAIN) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
