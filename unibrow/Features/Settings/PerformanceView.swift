import SwiftUI

/// Settings → About → Guides → How Unibrow Works → Performance: what the app does to stay quick, in plain
/// terms. Keep it in step with `docs/PERFORMANCE.md`.
struct PerformanceView: View {
    var body: some View {
        List {
            Section {
                DocRow(
                    title: "Only What's Needed",
                    detail: "Unibrow reads straight from your machines and asks for as little as it can: one frame of a video for its thumbnail, the next few seconds of a video you're watching.",
                    systemImage: "gauge.with.dots.needle.67percent"
                )
            }

            Section("Browsing") {
                DocRow(
                    title: "Folders Stay Put",
                    detail: "Coming back to a folder refreshes it in place, so you stay where you were scrolled to. If the refresh fails, what was showing stays.",
                    systemImage: "folder"
                )
                DocRow(
                    title: "Quick Status Checks",
                    detail: "Every machine is checked at the same time, and a check gives up after 3 seconds. The last answer stays up while checking again, so rows don't flicker.",
                    systemImage: "dot.radiowaves.left.and.right"
                )
                DocRow(
                    title: "No Wait for the Right Address",
                    detail: "A machine's addresses are all tried at once, and the one that answers is remembered until the iPhone changes networks. The status check usually finds it first, so opening the machine connects straight away.",
                    systemImage: "arrow.triangle.branch"
                )
            }

            Section("Thumbnails") {
                DocRow(
                    title: "What's on Screen Goes First",
                    detail: "Thumbnails you can see load before anything else. Scroll past one and its download stops. The next few rows load quietly in the background, so they're usually ready when you get there.",
                    systemImage: "rectangle.stack"
                )
                DocRow(
                    title: "Out of the Way",
                    detail: "Up to 3 thumbnails are made at once. Over SMB they usually use their own connections, so they don't slow down browsing or a video you start.",
                    systemImage: "arrow.triangle.branch"
                )
                DocRow(
                    title: "Instant Photo Previews",
                    detail: "Most cameras tuck a small preview into the start of each JPEG. Unibrow shows that first, from the first 128 KB of the file, while the full thumbnail is made.",
                    systemImage: "photo"
                )
                DocRow(
                    title: "One Frame of Each Video",
                    detail: "A video's thumbnail is a frame about a second in, made from just the parts of the file needed to show it.",
                    systemImage: "film"
                )
                DocRow(
                    title: "Made Once",
                    detail: "Thumbnails are saved on this iPhone, so a folder you've seen before shows them right away. Each one only redraws its own tile when it arrives, not the whole folder.",
                    systemImage: "square.grid.3x3"
                )
            }

            Section("Photos") {
                DocRow(
                    title: "Next and Previous Ready",
                    detail: "Opening a photo shows its thumbnail right away while the full photo downloads. Then the photos either side load, so swiping is usually instant. Photos further away are let go, so a big folder uses no more memory than a small one.",
                    systemImage: "photo.stack"
                )
            }

            Section("Videos") {
                DocRow(
                    title: "Plays While It Loads",
                    detail: "Videos start right away and load a little ahead of where you're watching. Only the last ~16 MB is kept in memory, however long the video.",
                    systemImage: "play.rectangle"
                )
            }

            Section("Other Files") {
                DocRow(
                    title: "Downloaded, Then Opened",
                    detail: "Documents, audio, and photos like HEIC and RAW open in Quick Look, which needs the whole file first. You see progress while it downloads, and can cancel.",
                    systemImage: "doc.text.magnifyingglass"
                )
            }

            Section("SSH") {
                DocRow(
                    title: "One Login per Machine",
                    detail: "Terminal, Files over SFTP, Copy To, quick actions and Get Info share one connection to each machine. It stays open for 20 seconds after you're done, so going back and opening it again doesn't sign in again.",
                    systemImage: "apple.terminal"
                )
                DocRow(
                    title: "Recovers After Network Changes",
                    detail: "If the connection quietly died, say after switching from Wi-Fi to cellular, the next thing you open connects again on its own instead of failing.",
                    systemImage: "wifi"
                )
                DocRow(
                    title: "Quick Actions Skip the Login",
                    detail: "A quick action uses the machine's open connection when there is one. Run from Shortcuts, it opens a short one of its own. It waits for your shell to be ready before running, so a slow shell profile slows it down like it would a terminal.",
                    systemImage: "bolt"
                )
                DocRow(
                    title: "Parallel SFTP Reads",
                    detail: "SFTP waits for an answer to every request, so Unibrow keeps several reads going at once, and keeps recently read files open.",
                    systemImage: "arrow.down.circle"
                )
            }

            Section("Copying Between Machines") {
                DocRow(
                    title: "Direct When It Can",
                    detail: "When the machine a file is on has SSH, it sends the file to the other machine itself, as fast as the network between them allows. This iPhone only checks on it.",
                    systemImage: "arrow.left.arrow.right"
                )
                DocRow(
                    title: "Overlapped Through the Phone",
                    detail: "Otherwise the file passes through in 4 MB pieces, reading the next piece while the last one is written.",
                    systemImage: "iphone"
                )
            }

            Section {
                DocRow(
                    title: "The Network",
                    detail: "Everything waits on the connection to your machines. Over cellular or a VPN, expect thumbnails and videos to take longer than at home.",
                    systemImage: "network"
                )
                DocRow(
                    title: "Big Files",
                    detail: "A photo is downloaded in full before it's sharp, and a file in Quick Look before it opens, so very large ones take a moment.",
                    systemImage: "photo.badge.arrow.down"
                )
            } header: {
                Text("What Slows It Down")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Performance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        PerformanceView()
    }
}
