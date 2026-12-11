import SwiftUI

/// Connection icon picker: choose the host's OS logo (or the tab's generic glyph), then a background color.
struct OSLogoIconPicker: View {
    @Binding var icon: ConnectionIcon
    private let choices: [OSLogo]

    @State private var logo: OSLogo
    @State private var color: ConnectionIconColor

    init(icon: Binding<ConnectionIcon>, choices: [OSLogo]) {
        _icon = icon
        self.choices = choices
        let generic = choices.first ?? .terminal

        switch icon.wrappedValue {
        case .logo(let logo, let color):
            _logo = State(initialValue: choices.contains(logo) ? logo : generic)
            _color = State(initialValue: color)
        case .symbol(_, let color):
            // Icons saved before OS logos keep their color.
            _logo = State(initialValue: generic)
            _color = State(initialValue: color)
        case .emoji:
            _logo = State(initialValue: generic)
            _color = State(initialValue: .gray)
        }
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    ConnectionIconView(icon: .logo(logo, color: color), size: 72)
                    Spacer()
                }
                .padding(.vertical, 8)
            }

            Section("Logo") {
                HStack(spacing: 0) {
                    ForEach(choices) { option in
                        Button {
                            logo = option
                        } label: {
                            VStack(spacing: 6) {
                                ConnectionIconView(
                                    icon: .logo(option, color: option == logo ? color : .gray),
                                    size: 48
                                )
                                .opacity(option == logo ? 1 : 0.55)
                                .overlay {
                                    if option == logo {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(.tint, lineWidth: 2)
                                            .padding(-4)
                                    }
                                }

                                Text(option.title)
                                    .font(.caption)
                                    .foregroundStyle(option == logo ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.title)
                        .accessibilityAddTraits(option == logo ? .isSelected : [])
                    }
                }
                .padding(.vertical, 8)
            }

            Section("Background") {
                IconColorGrid(selection: $color)
            }
        }
        .navigationTitle("Icon")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: logo) { _, _ in commit() }
        .onChange(of: color) { _, _ in commit() }
    }

    private func commit() {
        icon = .logo(logo, color: color)
    }
}

/// Row of color swatches shared by the icon pickers.
struct IconColorGrid: View {
    @Binding var selection: ConnectionIconColor

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 12)], spacing: 12) {
            ForEach(ConnectionIconColor.allCases) { color in
                Button {
                    selection = color
                } label: {
                    Circle()
                        .fill(color.color.gradient)
                        .frame(width: 32, height: 32)
                        .overlay {
                            if color == selection {
                                Image(systemName: "checkmark")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.rawValue.capitalized)
                .accessibilityAddTraits(color == selection ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    @Previewable @State var icon = ConnectionIcon.terminalDefault
    NavigationStack {
        OSLogoIconPicker(icon: $icon, choices: OSLogo.terminalChoices)
    }
}


/// The icon tile shown next to a connection's name on the add/edit forms.
/// Tapping it opens the icon picker; the small pencil badge hints at that.
struct EditableConnectionIcon: View {
    let icon: ConnectionIcon
    var size: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ConnectionIconView(icon: icon, size: size)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .tint)
                        .font(.system(size: size * 0.42))
                        .background(Circle().fill(Color(.systemBackground)).padding(1))
                        .offset(x: size * 0.18, y: size * 0.18)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change Icon")
    }
}
