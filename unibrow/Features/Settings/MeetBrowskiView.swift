import SwiftUI

/// Settings → About → Meet Browski: the Cyclops from the app icon, looking
/// around and blinking, and a little about him.
struct MeetBrowskiView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                BrowskiView()
                    .frame(maxWidth: 240)
                    // Rounded like the app icon.
                    .clipShape(RoundedRectangle(cornerRadius: 54, style: .continuous))
                    .padding(.top, 8)

                VStack(spacing: 6) {
                    Text("Browski")
                        .font(.largeTitle.bold())
                    Text("Unibrow's one-eyed file finder")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 16) {
                    Text("Browski has one big eye, one magnificent brow, and one job: helping you see all your files, wherever they live.")
                    Text("He peeks into the folders your Mac, PC or NAS shares, and over SSH into your servers, so every machine's files are in one place, a tap away.")
                    Text("When files need to move, he carries them: Copy To sends them between your machines, straight from one to the other when it can.")
                    Text("And when you'd rather type than tap, he holds the terminal door open too.")
                }
                .font(.body)
                .frame(maxWidth: 560, alignment: .leading)

                Text("He's always looking around. Tap him to say hi, or hold him to make him close his eye.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Meet Browski")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Browski himself: the Cyclops app icon, animated. The `Browski` image is the
/// icon without its eye; the eye is drawn live on top (running off the bottom,
/// as in the icon) so it can look around and blink. At rest it matches the
/// icon exactly. Sizes and positions are in the icon's 1024-point units.
struct BrowskiView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Where the iris sits, from the middle of the eye.
    @State private var look = BrowskiView.rest
    /// 0 is open, 1 is shut.
    @State private var lid: CGFloat = 0
    /// A finger is on him: his eye stays shut until it lifts.
    @State private var isHeld = false

    private static let imageSize = CGSize(width: 1024, height: 1024)
    private static let eyeCenter = CGPoint(x: 512, y: 1110)
    private static let eyeRadius: CGFloat = 360
    private static let irisRadius: CGFloat = eyeRadius * 0.58
    private static let pupilRadius: CGFloat = irisRadius * 0.55
    private static let glintRadius: CGFloat = pupilRadius * 0.26
    /// How far the iris can wander from the middle and stay inside the white.
    private static let reach: CGFloat = eyeRadius - irisRadius - 24
    /// Where the iris sits in the icon: looking up.
    private static let rest = CGSize(width: 0, height: -78)
    /// The lowest the iris goes. Most of the eye is below the icon's edge, so
    /// he only looks around its top half, where you can see him do it.
    private static let lowest: CGFloat = -36

    private static let skin = Color(red: 0xE0 / 255, green: 0xB2 / 255, blue: 0x89 / 255)
    private static let lash = Color(red: 0x3A / 255, green: 0x21 / 255, blue: 0x11 / 255)
    private static let iris = Color(red: 0x3D / 255, green: 0xA8 / 255, blue: 0x5A / 255)
    private static let pupil = Color(red: 0x10 / 255, green: 0x18 / 255, blue: 0x28 / 255)

    var body: some View {
        Image("Browski")
            .resizable()
            .aspectRatio(Self.imageSize, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let scale = proxy.size.width / Self.imageSize.width
                    eye
                        .frame(width: Self.eyeRadius * 2, height: Self.eyeRadius * 2)
                        .scaleEffect(scale, anchor: .topLeading)
                        .offset(
                            x: (Self.eyeCenter.x - Self.eyeRadius) * scale,
                            y: (Self.eyeCenter.y - Self.eyeRadius) * scale
                        )
                }
            }
            // The eye runs off the bottom, as in the icon.
            .clipped()
            .contentShape(Rectangle())
            // Touching him shuts his eye, and it stays shut while you hold on.
            // Letting go opens it, looking at you, so a tap is a wink hello.
            .onLongPressGesture(minimumDuration: 0.4, perform: {}, onPressingChanged: { pressing in
                pressing ? closeEye() : openEye()
            })
            .accessibilityElement()
            .accessibilityLabel("Browski, a cyclops with one big green eye and a bushy unibrow")
            .accessibilityAddTraits(.isImage)
            .task(id: reduceMotion) { await lookAround() }
            .task(id: reduceMotion) { await blink() }
    }

    /// The white, the iris and pupil (the pupil leads a little, so the eye looks
    /// round), and the lid that comes down for a blink.
    private var eye: some View {
        let r = Self.eyeRadius
        return ZStack {
            Circle().fill(.white)
            ZStack {
                Circle()
                    .fill(Self.iris)
                    .frame(width: Self.irisRadius * 2, height: Self.irisRadius * 2)
                    .offset(look)
                Circle()
                    .fill(Self.pupil)
                    .frame(width: Self.pupilRadius * 2, height: Self.pupilRadius * 2)
                    .offset(pupilOffset)
                Circle()
                    .fill(.white)
                    .frame(width: Self.glintRadius * 2, height: Self.glintRadius * 2)
                    .offset(
                        x: pupilOffset.width + Self.pupilRadius * 0.42,
                        y: pupilOffset.height - Self.pupilRadius * 0.4
                    )
            }
        }
        .frame(width: r * 2, height: r * 2)
        .clipShape(Circle())
        .overlay {
            // A touch wider than the eye, so a shut lid hides the white's soft edge.
            // Open, the lid and its lash line sit above the eye and are clipped away.
            ZStack {
                Eyelid(closed: lid)
                    .fill(Self.skin)
                Eyelid(closed: lid)
                    .edge
                    .stroke(Self.lash, style: StrokeStyle(lineWidth: 14, lineCap: .round))
            }
            .clipShape(Circle().inset(by: -6))
        }
    }

    /// The pupil leads the iris a little, as in the icon (22 points further up
    /// at rest), so the eye reads as round.
    private var pupilOffset: CGSize {
        CGSize(width: look.width * 1.2, height: look.height * 1.2 - 6.4)
    }

    /// Glances somewhere new every second or few, sometimes back to the icon's look.
    private func lookAround() async {
        guard !reduceMotion else {
            look = Self.rest
            return
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Double.random(in: 0.9...2.6)))
            guard !Task.isCancelled else { return }
            let target: CGSize
            if Bool.random(probability: 0.25) {
                target = Self.rest
            } else {
                // Somewhere across the top of the eye: left, right, up, or in between.
                let angle = Double.random(in: (.pi * 1.0)...(.pi * 2.0))
                let distance = Self.reach * CGFloat.random(in: 0.6...1)
                target = CGSize(
                    width: cos(angle) * distance,
                    height: min(sin(angle) * distance, Self.lowest)
                )
            }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                look = target
            }
        }
    }

    /// Blinks every few seconds, now and then twice in a row.
    private func blink() async {
        guard !reduceMotion else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Double.random(in: 2.2...5)))
            guard !Task.isCancelled else { return }
            await blinkOnce()
            if Bool.random(probability: 0.2) {
                try? await Task.sleep(for: .milliseconds(160))
                await blinkOnce()
            }
        }
    }

    private func blinkOnce() async {
        guard !isHeld else { return }
        withAnimation(.easeIn(duration: 0.08)) { lid = 1 }
        try? await Task.sleep(for: .milliseconds(110))
        // Held shut in the meantime: leave it shut.
        guard !isHeld else { return }
        withAnimation(.easeOut(duration: 0.14)) { lid = 0 }
        try? await Task.sleep(for: .milliseconds(140))
    }

    private func closeEye() {
        isHeld = true
        withAnimation(.easeIn(duration: 0.08)) { lid = 1 }
    }

    /// Opens up looking right at you.
    private func openEye() {
        isHeld = false
        look = CGSize(width: 0, height: Self.lowest)
        withAnimation(.easeOut(duration: 0.16)) { lid = 0 }
    }
}

/// The upper lid, coming down over the eye: everything above a gently curved
/// edge. `closed` 0 is open (above the eye), 1 is shut.
private struct Eyelid: Shape {
    var closed: CGFloat

    var animatableData: CGFloat {
        get { closed }
        set { closed = newValue }
    }

    /// How far the edge dips in the middle, as a share of the eye's height.
    private static let sag: CGFloat = 0.12

    func path(in rect: CGRect) -> Path {
        let (left, right, middle) = edgePoints(in: rect)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: right)
        path.addQuadCurve(to: left, control: middle)
        path.closeSubpath()
        return path
    }

    /// Just the lid's edge, for the lash line.
    var edge: EyelidEdge { EyelidEdge(closed: closed) }

    fileprivate func edgePoints(in rect: CGRect) -> (CGPoint, CGPoint, CGPoint) {
        // Shut, the edge sits past the bottom so the whole eye is covered.
        let sag = rect.height * Self.sag
        let y = rect.minY - sag + closed * (rect.height + sag * 2)
        return (
            CGPoint(x: rect.minX, y: y - sag),
            CGPoint(x: rect.maxX, y: y - sag),
            CGPoint(x: rect.midX, y: y + sag)
        )
    }
}

private struct EyelidEdge: Shape {
    var closed: CGFloat

    var animatableData: CGFloat {
        get { closed }
        set { closed = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let (left, right, middle) = Eyelid(closed: closed).edgePoints(in: rect)
        var path = Path()
        path.move(to: left)
        path.addQuadCurve(to: right, control: middle)
        return path
    }
}

private extension Bool {
    static func random(probability: Double) -> Bool {
        Double.random(in: 0..<1) < probability
    }
}

#Preview {
    NavigationStack {
        MeetBrowskiView()
    }
}
