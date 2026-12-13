import SwiftUI
import UIKit

/// The sheet a quick action runs in: what it prints, in the terminal's colors,
/// and how it ended. Closing the sheet stops a command that's still running.
struct QuickActionOutputView: View {
    @ObservedObject var run: QuickActionRun
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @State private var task: Task<Void, Never>?
    @State private var copied = false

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
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { start() }
        .onDisappear { task?.cancel() }
    }

    // MARK: - Output

    private var output: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if run.isTruncated {
                        Text("Earlier output was cut off.")
                            .font(.caption)
                            .foregroundStyle(theme.terminalForeground.opacity(0.6))
                    }

                    if run.output.isEmpty {
                        if !run.isRunning {
                            Text("No output.")
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(theme.terminalForeground.opacity(0.6))
                        }
                    } else {
                        Text(run.output)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(theme.terminalForeground)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("end")
                }
                .padding(14)
            }
            .background(theme.terminalBackground)
            .onChange(of: run.output) { _, _ in
                proxy.scrollTo("end", anchor: .bottom)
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
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch run.state {
        case .connecting, .running:
            ProgressView()
                .controlSize(.small)
        case .finished(let exitCode):
            Image(systemName: exitCode == 0 ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(exitCode == 0 ? .green : .red)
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
        case .finished(let exitCode): "Exited with code \(exitCode)"
        case .failed(let message): message
        case .stopped: "Stopped"
        }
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
            .disabled(run.output.isEmpty)

            if run.isRunning {
                Button {
                    task?.cancel()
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
        task?.cancel()
        copied = false
        let run = run
        task = Task { await run.execute() }
    }
}
