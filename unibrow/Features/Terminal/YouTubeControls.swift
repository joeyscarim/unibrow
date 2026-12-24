import SwiftUI
import UIKit

/// YouTube's keyboard shortcuts as a TV remote, pressed on the computer (see
/// `YouTubeShortcut`): a round pad in the middle (play/pause at its center,
/// ◀ ▶ ten seconds back and forward, ▲ ▼ volume), YouTube's other keys to
/// its left (full screen, search, jumps in a menu) and the browser's (back,
/// full screen, zoom) to its right, each group one capsule; mute is in the
/// panel's bottom row. Keys act as soon as they're touched, like a remote's, and
/// volume and seeking repeat while held. Shown in the touchpad panel in place of the pad; keys
/// go to the app in front, so the video's page needs to be.
struct YouTubeControls: View {
    let remote: RemoteComputer

    private typealias Shortcut = YouTubeShortcut

    var body: some View {
        HStack(spacing: 0) {
            // YouTube's.
            KeyCapsule {
                key(Shortcut.fullScreen, at: .top)
                divider
                key(Shortcut.search)
                divider
                JumpMenu(send: send, end: .bottom)
            }
            Spacer(minLength: 12)
            DirectionPad(send: send)
                .aspectRatio(1, contentMode: .fit)
                .padding(14)
            Spacer(minLength: 12)
            // The browser's.
            KeyCapsule {
                key(Shortcut.back, at: .top)
                divider
                key(Shortcut.browserFullScreen)
                divider
                key(Shortcut.zoomIn)
                divider
                key(Shortcut.zoomOut, at: .bottom)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
    }

    private func send(_ shortcut: YouTubeShortcut) {
        remote.press(shortcut)
    }

    /// A section of a capsule; the capsule is its background.
    private func key(_ shortcut: YouTubeShortcut, at end: KeyCapsuleEnd? = nil) -> some View {
        RemoteKey(shortcut: shortcut, shape: Rectangle(), restingOpacity: 0, send: send) {
            Image(systemName: shortcut.systemImage)
                .font(.system(size: 15))
                .offset(y: end?.iconNudge ?? 0)
        }
        .frame(height: capsuleKeyHeight)
    }

    private var divider: some View {
        KeyCapsuleDivider()
    }
}

/// The height of a key in a `KeyCapsule`.
private let capsuleKeyHeight: CGFloat = 42

/// The key at a capsule's rounded end. Its corners are cut away, so an icon
/// at its true center looks too close to the end; it goes a little toward
/// the middle instead.
private enum KeyCapsuleEnd {
    case top
    case bottom

    var iconNudge: CGFloat {
        switch self {
        case .top: 2
        case .bottom: -2
        }
    }
}

/// Keys stacked in one tall capsule, so a group reads as one.
private struct KeyCapsule<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 0, content: content)
            .frame(width: 50)
            .background(Capsule().fill(theme.terminalForeground.opacity(0.1)))
            .clipShape(Capsule())
    }
}

private struct KeyCapsuleDivider: View {
    @Environment(\.appTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.terminalForeground.opacity(0.15))
            .frame(height: 1)
    }
}

/// YouTube's jumps (start, 20%, …) in a menu behind one key, as they're
/// seldom needed.
private struct JumpMenu: View {
    let send: (YouTubeShortcut) -> Void
    var end: KeyCapsuleEnd? = nil

    var body: some View {
        Menu {
            ForEach(YouTubeShortcut.jumps) { jump in
                Button(jump.jumpPercent == 0 ? "Start" : "\(jump.jumpPercent ?? 0)%") {
                    send(jump)
                }
            }
        } label: {
            Image(systemName: "arrow.right.to.line")
                .font(.system(size: 15))
                .offset(y: end?.iconNudge ?? 0)
                .frame(maxWidth: .infinity)
                .frame(height: capsuleKeyHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Jump To")
    }
}

/// The round pad: one disc, its four quarters keys (each lights up while
/// pressed), around a play/pause button.
private struct DirectionPad: View {
    let send: (YouTubeShortcut) -> Void
    @Environment(\.appTheme) private var theme

    private typealias Shortcut = YouTubeShortcut

    var body: some View {
        ZStack {
            Circle()
                .fill(theme.terminalForeground.opacity(0.1))
            segment(.up, Shortcut.volumeUp, "speaker.plus.fill")
            segment(.down, Shortcut.volumeDown, "speaker.minus.fill")
            segment(.left, Shortcut.back10, "gobackward.10")
            segment(.right, Shortcut.forward10, "goforward.10")
            RemoteKey(shortcut: Shortcut.playPause, shape: PadCenter(), prominent: true, send: send) {
                Image(systemName: "playpause.fill")
                    .font(.system(size: 22))
            }
        }
    }

    private func segment(_ direction: PadSegment.Direction, _ shortcut: YouTubeShortcut, _ symbol: String) -> some View {
        RemoteKey(shortcut: shortcut, shape: PadSegment(direction: direction), repeats: true, restingOpacity: 0, send: send) {
            GeometryReader { geometry in
                let radius = min(geometry.size.width, geometry.size.height) / 2
                let offset = direction.unit
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .position(
                        x: geometry.size.width / 2 + offset.dx * radius * PadSegment.labelRadius,
                        y: geometry.size.height / 2 + offset.dy * radius * PadSegment.labelRadius
                    )
            }
        }
    }
}

/// A key in its shape, acting the moment it's touched (and again and again
/// while held, if it `repeats`), and lit while pressed.
private struct RemoteKey<KeyShape: Shape, Content: View>: View {
    let shortcut: YouTubeShortcut
    let shape: KeyShape
    let repeats: Bool
    let prominent: Bool
    /// How much the key shows when not pressed (0 for a section of a bar
    /// that has its own background).
    let restingOpacity: Double
    let send: (YouTubeShortcut) -> Void
    @ViewBuilder let label: () -> Content

    @Environment(\.appTheme) private var theme
    @State private var isPressed = false
    @State private var repeatTask: Task<Void, Never>?

    init(
        shortcut: YouTubeShortcut,
        shape: KeyShape,
        repeats: Bool = false,
        prominent: Bool = false,
        restingOpacity: Double = 0.1,
        send: @escaping (YouTubeShortcut) -> Void,
        @ViewBuilder label: @escaping () -> Content
    ) {
        self.shortcut = shortcut
        self.shape = shape
        self.repeats = repeats
        self.prominent = prominent
        self.restingOpacity = restingOpacity
        self.send = send
        self.label = label
    }

    var body: some View {
        shape
            .fill(theme.terminalForeground.opacity(isPressed ? 0.3 : (prominent ? 0.2 : restingOpacity)))
            .overlay { label() }
            .contentShape(shape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !isPressed { press() }
                    }
                    .onEnded { _ in release() }
            )
            .onDisappear { release() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shortcut.title)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { send(shortcut) }
    }

    private func press() {
        isPressed = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        send(shortcut)
        guard repeats else { return }
        repeatTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
                send(shortcut)
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
    }

    private func release() {
        isPressed = false
        repeatTask?.cancel()
        repeatTask = nil
    }
}

/// A quarter of the pad's ring, facing one way, with a little gap to its
/// neighbors and to the center.
private struct PadSegment: Shape {
    enum Direction {
        case up, down, left, right

        var unit: CGVector {
            switch self {
            case .up: CGVector(dx: 0, dy: -1)
            case .down: CGVector(dx: 0, dy: 1)
            case .left: CGVector(dx: -1, dy: 0)
            case .right: CGVector(dx: 1, dy: 0)
            }
        }

        /// Its middle, in degrees clockwise from the right.
        var angle: Double {
            switch self {
            case .right: 0
            case .down: 90
            case .left: 180
            case .up: 270
            }
        }
    }

    let direction: Direction

    static let innerRadius: CGFloat = 0.4
    static let labelRadius: CGFloat = 0.7

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * Self.innerRadius
        let start = Angle(degrees: direction.angle - 45)
        let end = Angle(degrees: direction.angle + 45)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// The play/pause button in the middle of the pad.
private struct PadCenter: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2 * PadSegment.innerRadius
        return Path(ellipseIn: CGRect(x: rect.midX - radius, y: rect.midY - radius, width: radius * 2, height: radius * 2))
    }
}
