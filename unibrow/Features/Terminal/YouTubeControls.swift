import SwiftUI
import UIKit

/// YouTube's keyboard shortcuts as a TV remote, pressed on the Mac (see
/// `YouTubeShortcut`): a round pad in the middle (play/pause at its center,
/// ◀ ▶ ten seconds back and forward, ▲ ▼ volume), YouTube's other keys to
/// its left and the browser's (back, full screen, zoom) to its right. Keys
/// act as soon as they're touched, like a remote's, and volume and seeking
/// repeat while held. The jumps are in the panel's bottom row
/// (`YouTubeJumpBar`). Shown in the touchpad panel in place of the pad; keys
/// go to the app in front, so the video's page needs to be.
struct YouTubeControls: View {
    let remote: RemoteMac

    private typealias Shortcut = YouTubeShortcut

    var body: some View {
        HStack(spacing: 0) {
            // YouTube's.
            VStack(spacing: 6) {
                key(Shortcut.mute)
                key(Shortcut.fullScreen)
                key(Shortcut.search)
            }
            .frame(width: 44)
            Spacer(minLength: 12)
            DirectionPad(send: send)
                .aspectRatio(1, contentMode: .fit)
                .padding(14)
            Spacer(minLength: 12)
            // The browser's.
            VStack(spacing: 6) {
                key(Shortcut.back)
                key(Shortcut.browserFullScreen)
                key(Shortcut.zoomIn)
                key(Shortcut.zoomOut)
            }
            .frame(width: 44)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
    }

    private func send(_ shortcut: YouTubeShortcut) {
        remote.send([shortcut.command])
    }

    private func key(_ shortcut: YouTubeShortcut) -> some View {
        RemoteKey(shortcut: shortcut, shape: Circle(), send: send) {
            Image(systemName: shortcut.systemImage)
                .font(.system(size: 15))
        }
        .frame(width: 38, height: 38)
    }
}

/// YouTube's jumps (0%, 20%, …) as one bar in sections, like a segmented
/// control, for the panel's bottom row; a section lights up while pressed.
struct YouTubeJumpBar: View {
    let remote: RemoteMac
    @Environment(\.appTheme) private var theme

    private static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(YouTubeShortcut.jumps.enumerated()), id: \.element.id) { index, jump in
                if index > 0 {
                    Rectangle()
                        .fill(theme.terminalForeground.opacity(0.15))
                        .frame(width: 1)
                        .padding(.vertical, 11)
                }
                RemoteKey(shortcut: jump, shape: Rectangle(), restingOpacity: 0, send: send) {
                    Text("\(jump.jumpPercent ?? 0)%")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                }
            }
        }
        .background(Self.shape.fill(theme.terminalForeground.opacity(0.12)))
        .clipShape(Self.shape)
    }

    private func send(_ shortcut: YouTubeShortcut) {
        remote.send([shortcut.command])
    }
}

/// The round pad: four arcs around a play/pause button.
private struct DirectionPad: View {
    let send: (YouTubeShortcut) -> Void

    private typealias Shortcut = YouTubeShortcut

    var body: some View {
        ZStack {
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
        RemoteKey(shortcut: shortcut, shape: PadSegment(direction: direction), repeats: true, send: send) {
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
    private static let gapDegrees = 2.5

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * Self.innerRadius
        let start = Angle(degrees: direction.angle - 45 + Self.gapDegrees)
        let end = Angle(degrees: direction.angle + 45 - Self.gapDegrees)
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
        let radius = min(rect.width, rect.height) / 2 * (PadSegment.innerRadius - 0.05)
        return Path(ellipseIn: CGRect(x: rect.midX - radius, y: rect.midY - radius, width: radius * 2, height: radius * 2))
    }
}
