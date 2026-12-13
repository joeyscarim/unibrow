import SwiftUI

/// How a tab shows its machines: rows in a list, or tiles in a grid.
enum MachineListLayout: String, CaseIterable, Identifiable {
    case list
    case tiles

    static let filesStorageKey = "files_machine_layout"
    static let terminalStorageKey = "terminal_machine_layout"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .list: "List"
        case .tiles: "Tiles"
        }
    }

    var systemImage: String {
        switch self {
        case .list: "list.bullet"
        case .tiles: "square.grid.2x2"
        }
    }
}

/// A tab's machines as a list or as tiles. A machine's actions (Edit, Delete)
/// show when its row is swiped, or in a tile's context menu. `below` goes under
/// the machines (the Terminal tab's quick actions): in the list it should be a
/// `Section`; with tiles it's laid out as given.
struct MachineCollection<Item: View, Actions: View, Empty: View, Below: View>: View {
    let layout: MachineListLayout
    let machines: [Machine]
    let item: (Machine) -> Item
    let actions: (Machine) -> Actions
    /// Lets the list be reordered. Tiles can't be.
    let onMove: ((IndexSet, Int) -> Void)?
    let empty: () -> Empty
    let below: () -> Below
    /// A header over the machines, e.g. when something else is listed too.
    let machinesTitle: String?
    /// A note under the machines.
    let machinesFooter: String?
    /// Shows `below` even with no machines, under `empty` (which is then laid
    /// out as a list).
    let showsBelowWhenEmpty: Bool

    init(
        layout: MachineListLayout,
        machines: [Machine],
        onMove: ((IndexSet, Int) -> Void)? = nil,
        machinesTitle: String? = nil,
        machinesFooter: String? = nil,
        showsBelowWhenEmpty: Bool = false,
        @ViewBuilder item: @escaping (Machine) -> Item,
        @ViewBuilder actions: @escaping (Machine) -> Actions,
        @ViewBuilder empty: @escaping () -> Empty,
        @ViewBuilder below: @escaping () -> Below
    ) {
        self.layout = layout
        self.machines = machines
        self.onMove = onMove
        self.machinesTitle = machinesTitle
        self.machinesFooter = machinesFooter
        self.showsBelowWhenEmpty = showsBelowWhenEmpty
        self.item = item
        self.actions = actions
        self.empty = empty
        self.below = below
    }

    var body: some View {
        // The empty message is laid out for a list, so it stays one either way.
        if layout == .tiles && !machines.isEmpty {
            tiles
        } else {
            list
        }
    }

    private var list: some View {
        List {
            if machines.isEmpty {
                empty()
                if showsBelowWhenEmpty {
                    below()
                }
            } else {
                Section {
                    ForEach(machines) { machine in
                        item(machine)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                actions(machine)
                            }
                    }
                    .onMove(perform: onMove)
                } header: {
                    if let machinesTitle {
                        Text(machinesTitle)
                    }
                } footer: {
                    if let machinesFooter {
                        Text(machinesFooter)
                    }
                }
                below()
            }
        }
        .listStyle(.insetGrouped)
    }

    private var tiles: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let machinesTitle {
                    TileSectionHeader(title: machinesTitle)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(machines) { machine in
                        item(machine)
                            .buttonStyle(.plain)
                            .contextMenu {
                                actions(machine)
                            }
                    }
                }

                if let machinesFooter {
                    Text(machinesFooter)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }

                below()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(.systemGroupedBackground))
    }
}

extension MachineCollection where Below == EmptyView {
    init(
        layout: MachineListLayout,
        machines: [Machine],
        onMove: ((IndexSet, Int) -> Void)? = nil,
        machinesTitle: String? = nil,
        machinesFooter: String? = nil,
        @ViewBuilder item: @escaping (Machine) -> Item,
        @ViewBuilder actions: @escaping (Machine) -> Actions,
        @ViewBuilder empty: @escaping () -> Empty
    ) {
        self.init(layout: layout, machines: machines, onMove: onMove, machinesTitle: machinesTitle, machinesFooter: machinesFooter, item: item, actions: actions, empty: empty) {
            EmptyView()
        }
    }
}

/// A section header for the tiles layout, styled like a list's.
struct TileSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.top, 4)
    }
}

/// The toolbar button that switches a tab between a list and tiles. It shows
/// the layout it switches to.
struct MachineLayoutToggle: View {
    @Binding var layout: MachineListLayout

    var body: some View {
        Button {
            withAnimation {
                layout = layout == .list ? .tiles : .list
            }
        } label: {
            let next: MachineListLayout = layout == .list ? .tiles : .list
            Image(systemName: next.systemImage)
        }
        .accessibilityLabel(layout == .list ? "Show as Tiles" : "Show as List")
    }
}

/// A machine shown as a tile: the icon with its Local/Remote tag beside it, then
/// the name, the address, and the line of service statuses.
struct MachineTileLabel<Badge: View, Labels: View>: View {
    let icon: ConnectionIcon
    let name: String
    let address: String
    var detail: String?
    @ViewBuilder let badge: Badge
    @ViewBuilder let labels: Labels

    @ScaledMetric(relativeTo: .caption) private var labelsHeight: CGFloat = 18

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                ConnectionIconView(icon: icon, size: 44)
                Spacer(minLength: 4)
                badge
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)

                Text(address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(spacing: 8) {
                labels
            }
            .frame(height: labelsHeight)

            if let detail {
                Label(detail, systemImage: "link")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A machine's row in a nested list (Quick Actions, Favorites): its icon and
/// name, and how many things it has.
struct MachineGroupLabel: View {
    /// Nil for things that aren't tied to one machine.
    let machine: Machine?
    /// Instead of the machine's icon, e.g. for Files App folders.
    var icon: ConnectionIcon? = nil
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            if let icon = icon ?? machine?.displayIcon {
                ConnectionIconView(icon: icon, size: 28)
            } else {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            Text(title)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(count, format: .number)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// `MachineGroupLabel` as a tile-layout bar with a chevron, which shows or
/// hides the machine's tiles below it.
struct MachineGroupTileHeader: View {
    let machine: Machine?
    var icon: ConnectionIcon? = nil
    let title: String
    let count: Int
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.snappy) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                MachineGroupLabel(machine: machine, icon: icon, title: title, count: count)
                ExpandChevron(isExpanded: isExpanded)
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

/// `MachineGroupLabel` as a list row that shows or hides the machine's rows
/// below it. Its chevron points down and up, not right, so it doesn't look
/// like a row that opens a new screen.
struct MachineGroupDisclosureRow: View {
    let machine: Machine?
    var icon: ConnectionIcon? = nil
    let title: String
    let count: Int
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.snappy) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                MachineGroupLabel(machine: machine, icon: icon, title: title, count: count)
                ExpandChevron(isExpanded: isExpanded)
            }
            // Plain colors, not the button's tint.
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
        }
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

/// Down when closed, up when open.
private struct ExpandChevron: View {
    let isExpanded: Bool

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isExpanded ? 180 : 0))
            .accessibilityHidden(true)
    }
}

/// Which groups of a nested list are expanded, kept as IDs joined by "," in
/// AppStorage so they stay open between launches.
enum ExpandedGroups {
    static func binding(_ storage: Binding<String>, id: String) -> Binding<Bool> {
        Binding(
            get: { storage.wrappedValue.split(separator: ",").contains { $0 == id } },
            set: { expanded in
                var ids = storage.wrappedValue.split(separator: ",").map(String.init).filter { $0 != id }
                if expanded { ids.append(id) }
                storage.wrappedValue = ids.joined(separator: ",")
            }
        )
    }
}
