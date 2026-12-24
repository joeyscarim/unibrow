import AppKit
import SwiftUI

/// Every upload, download and copy, newest first, with how far along each is.
struct TransfersWindow: View {
    @EnvironmentObject private var queue: TransferQueue

    var body: some View {
        VStack(spacing: 0) {
            if queue.jobs.isEmpty {
                ContentUnavailableView(
                    "No Transfers",
                    systemImage: "arrow.up.arrow.down",
                    description: Text("Uploads, downloads and copies show up here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(queue.jobs.reversed()) { job in
                        TransferRow(job: job, queue: queue)
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Stop All") { queue.cancelAll() }
                    .disabled(queue.activeCount == 0)
                Button("Clear Finished") { queue.clearFinished() }
                    .disabled(!queue.jobs.contains { $0.state.isOver })
            }
            .padding(10)
        }
        .frame(minWidth: 440, minHeight: 260)
    }

    private var summary: String {
        let active = queue.activeCount
        if active > 0 {
            return active == 1 ? "1 in progress" : "\(active) in progress"
        }
        let failed = queue.jobs.count { if case .failed = $0.state { true } else { false } }
        if failed > 0 {
            return failed == 1 ? "1 didn't finish" : "\(failed) didn't finish"
        }
        return queue.jobs.isEmpty ? "" : "All done"
    }
}

struct TransferRow: View {
    @ObservedObject var job: TransferJob
    /// Only for the buttons. Not observed, so a row redraws when its own job
    /// moves rather than whenever any of them does.
    let queue: TransferQueue
    @State private var showsProblems = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(job.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if job.state == .running {
                    if let fraction = job.fractionComplete {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(isFailed ? Color.red : Color.secondary)
                    .lineLimit(2)
                    .help(fullDetail)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 4)
            buttons
        }
        .padding(.vertical, 4)
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 6) {
            switch job.state {
            case .waiting, .running:
                rowButton("xmark.circle.fill", help: "Stop") { queue.cancel(job) }
                    .disabled(job.isStopping)
            case .finished:
                if let url = job.localURL {
                    rowButton("magnifyingglass.circle.fill", help: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                rowButton("xmark.circle", help: "Remove from the list") { queue.remove(job) }
            case .failed, .cancelled:
                if job.progress.problemCount > 0 {
                    rowButton("list.bullet.circle", help: "What couldn't be copied") { showsProblems = true }
                        .popover(isPresented: $showsProblems) { problems }
                }
                rowButton("arrow.clockwise.circle.fill", help: job.isDirect ? "Try again" : "Try again, carrying on from what's already copied") {
                    queue.retry(job)
                }
                rowButton("xmark.circle", help: "Remove from the list") { queue.remove(job) }
            }
        }
    }

    private func rowButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }

    private var problems: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(job.progress.problemCount == 1 ? "1 item couldn't be copied" : "\(job.progress.problemCount) items couldn't be copied")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(job.progress.problems) { problem in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(problem.path)
                                .font(.callout.weight(.medium))
                                .lineLimit(2)
                                .truncationMode(.middle)
                            Text(problem.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if job.progress.problemCount > job.progress.problems.count {
                        Text("…and \(job.progress.problemCount - job.progress.problems.count) more.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(width: 380, height: 260)
    }

    // MARK: Words

    private var isFailed: Bool {
        if case .failed = job.state { true } else { false }
    }

    private var icon: String {
        switch job.state {
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "stop.circle"
        case .waiting, .running:
            switch job.direction {
            case .upload: "arrow.up.circle"
            case .download: "arrow.down.circle"
            case .copy: "arrow.right.circle"
            }
        }
    }

    private var tint: Color {
        switch job.state {
        case .finished: .green
        case .failed: .orange
        case .cancelled, .waiting: .secondary
        case .running: .accentColor
        }
    }

    /// "to nas" for an upload, "from nas" for a download, "from nas to mini"
    /// for a copy, or "on nas" for one that stays on a machine. A copy the
    /// machine does itself is "directly from nas to mini".
    private var where_: String {
        let source = job.request.source.name
        let destination = job.request.destination.name
        switch job.direction {
        case .upload: return "to \(destination)"
        case .download: return "from \(source)"
        case .copy:
            let places = source == destination ? "on \(source)" : "from \(source) to \(destination)"
            return job.isDirect ? "directly \(places)" : places
        }
    }

    private var fullDetail: String {
        if case .failed(let message) = job.state { return message }
        return detail
    }

    private var detail: String {
        let progress = job.progress
        switch job.state {
        case .waiting:
            return "Waiting its turn, \(where_)"

        case .running:
            if job.isStopping { return "Stopping…" }
            guard let total = progress.bytesTotal else {
                return progress.filesFound > 0 ? "Counting, \(progress.filesFound) files so far…" : "Starting, \(where_)…"
            }
            var parts = ["\(FileKinds.size(progress.bytesDone)) of \(FileKinds.size(total))"]
            if job.isDirect {
                let source = job.request.source.name
                parts.append("\(source == job.request.destination.name ? "copied" : "sent") by \(source) itself")
            }
            if let files = progress.filesTotal, files > 1 {
                parts.append("file \(min(progress.filesDone + 1, files)) of \(files)")
            }
            if let speed = job.bytesPerSecond, speed > 0 {
                parts.append("\(FileKinds.size(Int64(speed)))/s")
            }
            if let seconds = job.secondsRemaining, seconds.isFinite, seconds >= 1 {
                let left = Duration.seconds(Int64(seconds)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
                parts.append("about \(left) left")
            }
            return parts.joined(separator: " — ")

        case .finished:
            var text = job.direction == .download ? "Downloaded \(where_)" : (job.direction == .upload ? "Uploaded \(where_)" : "Copied \(where_)")
            if let total = progress.bytesTotal {
                text += " — \(FileKinds.size(total))"
            }
            if let files = progress.filesTotal, job.isFolder == true {
                text += files == 1 ? ", 1 file" : ", \(files) files"
            }
            if progress.skipped > 0 {
                text += ". Left out \(progress.skipped) that \(progress.skipped == 1 ? "is a link to a folder or isn't a file" : "are links to folders or aren't files")."
            }
            return text

        case .failed(let message):
            return message.components(separatedBy: "\n\n").joined(separator: " ")

        case .cancelled:
            // A file stopped part-way is deleted; a folder keeps the files
            // that got across, unless the machine was copying it by itself.
            return job.isFolder == true && !job.isDirect ? "Stopped. The files already copied are still there." : "Stopped."
        }
    }
}
