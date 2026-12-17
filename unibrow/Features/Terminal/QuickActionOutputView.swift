import SwiftUI
import UIKit
import SwiftTerm

/// The sheet a quick action runs in: what it prints, shown in a terminal like
/// the Terminal tab's (colors, width, font), and how it ended. Closing the sheet stops a command that's still running
/// and lets go of the connection.
struct QuickActionOutputView: View {
    @ObservedObject var run: QuickActionRun
    /// Opens the machine's terminal, on the connection the run used.
    var openTerminal: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var copied = false
    private var terminalPreferences = StoredTerminalPreferences()

    var body: some View {
        NavigationStack {
            output
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    statusBar
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .hostKeyTrustAlert(challenge: run.pendingHostKey) { trusted in
                    run.resolveHostKey(trusted: trusted)
                }
        }
        // The terminal's colors all over, light or dark to match.
        .environment(\.colorScheme, theme.isDarkTerminal ? .dark : .light)
        .presentationBackground(theme.terminalBackground)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { start() }
        .onDisappear { run.close() }
    }

    // MARK: - Output

    private var output: some View {
        QuickActionTerminal(run: run, theme: theme, preferences: terminalPreferences.value)
            // Breathing room around the text, as in the terminal.
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .background(theme.terminalBackground)
            .overlay(alignment: .topLeading) {
                if !run.hasOutput, !run.isRunning {
                    Text("No output.")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(theme.terminalForeground.opacity(0.6))
                        .padding(14)
                }
            }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            statusIcon
            Text(statusText)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
            Spacer(minLength: 0)
            if let openTerminal {
                Button {
                    openTerminal()
                } label: {
                    Label("Open in Terminal", systemImage: "apple.terminal")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(theme.terminalBarBackground)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch run.state {
        case .connecting, .running:
            ProgressView()
                .controlSize(.small)
        case .finished(0):
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .finished(let exitCode) where Self.couldNotRun(exitCode):
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        case .finished:
            // Many commands use a nonzero code as an answer, not a failure:
            // `grep` and `pgrep` exit with 1 when nothing matched.
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .stopped:
            Image(systemName: "stop.circle.fill")
                .foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch run.state {
        case .connecting: "Connecting to \(run.machineName)…"
        case .running: "Running on \(run.machineName)…"
        case .finished(0): "Done"
        case .finished(127): "Command not found (code 127)"
        case .finished(126): "Command couldn't run (code 126)"
        case .finished(let exitCode): "Exited with code \(exitCode)"
        case .failed(let message): message
        case .stopped: "Stopped"
        }
    }

    /// The shell's codes for a command it couldn't find (127) or couldn't run (126).
    private static func couldNotRun(_ exitCode: Int) -> Bool {
        exitCode == 126 || exitCode == 127
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) {
                dismiss()
            }
        }

        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text(run.snippet.displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(run.machineName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                UIPasteboard.general.string = run.output
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .accessibilityLabel("Copy Output")
            .disabled(!run.hasOutput)

            if run.isRunning {
                Button {
                    run.stop()
                } label: {
                    Image(systemName: "stop.fill")
                }
                .accessibilityLabel("Stop")
            } else {
                Button {
                    start()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Run Again")
            }
        }
    }

    private func start() {
        copied = false
        run.start()
    }
}

/// A read-only terminal showing a quick action's output. It never takes the
/// keyboard; the command's terminal gets this view's size.
private struct QuickActionTerminal: UIViewRepresentable {
    let run: QuickActionRun
    let theme: AppTheme
    let preferences: TerminalPreferences

    func makeCoordinator() -> Coordinator {
        Coordinator(run: run)
    }

    func makeUIView(context: Context) -> TerminalView {
        let terminalView = ReadOnlyTerminalView(frame: .zero)
        terminalView.terminalDelegate = context.coordinator
        // Keep the text in place while the sheet resizes, instead of stretching it.
        terminalView.contentMode = .topLeft
        terminalView.apply(theme)
        terminalView.apply(preferences, previous: nil)
        context.coordinator.appliedTheme = theme
        context.coordinator.appliedPreferences = preferences
        run.onOutput = { [weak terminalView] bytes in
            terminalView?.feed(byteArray: bytes)
        }
        return terminalView
    }

    func updateUIView(_ terminalView: TerminalView, context: Context) {
        if context.coordinator.appliedPreferences != preferences {
            terminalView.apply(preferences, previous: context.coordinator.appliedPreferences)
            context.coordinator.appliedPreferences = preferences
        }
        if context.coordinator.appliedTheme != theme {
            terminalView.apply(theme)
            context.coordinator.appliedTheme = theme
        }
    }

    static func dismantleUIView(_ terminalView: TerminalView, coordinator: Coordinator) {
        coordinator.run.onOutput = nil
    }

    final class Coordinator: NSObject, TerminalViewDelegate {
        let run: QuickActionRun
        var appliedTheme: AppTheme?
        var appliedPreferences: TerminalPreferences?

        init(run: QuickActionRun) {
            self.run = run
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            run.resize(columns: newCols, rows: newRows)
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            run.send(Array(data))
        }

        func setTerminalTitle(source: TerminalView, title: String) {}

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func scrolled(source: TerminalView, position: Double) {}

        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

/// A terminal view that never brings up the keyboard.
private final class ReadOnlyTerminalView: TerminalView {
    override var canBecomeFirstResponder: Bool { false }
}
