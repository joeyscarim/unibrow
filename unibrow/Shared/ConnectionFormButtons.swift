import SwiftUI

/// The Test Connection + Save buttons at the bottom of the add/edit connection
/// forms, shared so Files and Terminal (adding or editing) look the same.
struct ConnectionFormButtons: View {
    let isTesting: Bool
    let canTest: Bool
    let canSave: Bool
    let onTest: () -> Void
    let onSave: () -> Void

    var body: some View {
        Section {
            Button(action: onTest) {
                HStack {
                    Label(isTesting ? "Connecting..." : "Test Connection", systemImage: "bolt.horizontal")
                    Spacer()
                    if isTesting {
                        ProgressView()
                    }
                }
            }
            .disabled(isTesting || !canTest)

            Button(action: onSave) {
                Label("Save Connection", systemImage: "square.and.arrow.down")
            }
            .disabled(!canSave)
        }
    }
}
