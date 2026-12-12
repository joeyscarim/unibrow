import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            FilesView()
                .tabItem {
                    Label("Files", systemImage: "folder")
                }

            TerminalConnectionsView()
                .tabItem {
                    Label("Terminal", systemImage: "apple.terminal")
                }

            MachinesView()
                .tabItem {
                    Label("Machines", systemImage: "externaldrive")
                }

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }
}

#Preview {
    ContentView()
}
