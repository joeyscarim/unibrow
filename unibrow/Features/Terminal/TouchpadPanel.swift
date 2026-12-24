import SwiftUI
import UIKit

/// What the touchpad panel can ask of the session screen.
struct TouchpadPanelActions {
    /// Brings up the keyboard, typing on the Mac.
    let showMacKeyboard: () -> Void
}

/// Shown in place of the keyboard: a touchpad that moves and clicks the
/// pointer on the computer at the other end (see `RemoteComputer`), a strip beside it
/// that scrolls, and left and right buttons under them. The pad can swap for
/// YouTube's controls (media), and stays swapped next time. Either way the
/// keyboard (typing on the Mac) and the switch between the two sit in the
/// same spots at the bottom right.
struct TouchpadPanel: View {
    @ObservedObject var remote: RemoteComputer
    let actions: TouchpadPanelActions
    @Environment(\.appTheme) private var theme
    @AppStorage("touchpadShowsYouTube") private var showsYouTube = false

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Group {
                    if showsYouTube {
                        YouTubeControls(remote: remote)
                            .opacity(isUsable ? 1 : 0.3)
                    } else {
                        // One pad, split: the touchpad, and the scroll strip,
                        // split where the keyboard and switch buttons below meet.
                        GeometryReader { geometry in
                            HStack(spacing: 0) {
                                TouchpadSurface(remote: remote)
                                divider
                                ScrollStrip(remote: remote)
                                    .frame(width: Self.sixth(of: geometry.size.width) + Self.rowSpacing / 2 - 0.5)
                                    .overlay { ridges }
                            }
                            .background(padBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }
                .allowsHitTesting(isUsable)

                status
                    .padding(16)
            }

            bottomRow
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .foregroundStyle(theme.terminalForeground)
        .background(theme.terminalBarBackground)
    }

    /// In sixths: L takes three (the most-used button) and R, the keyboard
    /// and the switch one each; L and R make one button, split. With the remote showing, mute takes L's
    /// place, so the keyboard and the switch don't move.
    private var bottomRow: some View {
        GeometryReader { geometry in
            let spacing = Self.rowSpacing
            let sixth = Self.sixth(of: geometry.size.width)
            HStack(spacing: spacing) {
                if showsYouTube {
                    button { remote.press(.mute) } label: {
                        Image(systemName: YouTubeShortcut.mute.systemImage)
                            .accessibilityLabel(YouTubeShortcut.mute.title)
                    }
                    .frame(width: sixth)
                    Spacer(minLength: 0)
                } else {
                    HStack(spacing: 0) {
                        button(filled: false) { remote.click(.left) } label: {
                            Text("L")
                                .font(.footnote.weight(.light))
                                .opacity(0.45)
                                .accessibilityLabel("Left Click")
                        }
                        .frame(width: sixth * 3 + spacing / 2)
                        divider
                        button(filled: false) { remote.click(.right) } label: {
                            Text("R")
                                .font(.footnote.weight(.light))
                                .opacity(0.45)
                                .accessibilityLabel("Right Click")
                        }
                    }
                    .frame(width: sixth * 4 + spacing)
                    .background(buttonBackground)
                }
                button(action: actions.showMacKeyboard) {
                    Image(systemName: "keyboard")
                        .accessibilityLabel("Type on the Computer")
                }
                .frame(width: sixth)
                button { showsYouTube.toggle() } label: {
                    Image(systemName: showsYouTube ? "computermouse" : "play.rectangle")
                        .accessibilityLabel(showsYouTube ? "Touchpad" : "YouTube Remote")
                }
                .frame(width: sixth)
            }
        }
        .frame(height: 44)
        .disabled(!isUsable)
    }

    private static let rowSpacing: CGFloat = 8

    /// A sixth of the bottom row, less its gaps.
    private static func sixth(of width: CGFloat) -> CGFloat {
        (width - rowSpacing * 3) / 6
    }

    private var divider: some View {
        Rectangle()
            .fill(theme.terminalForeground.opacity(0.15))
            .frame(width: 1)
    }

    private var buttonBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(theme.terminalForeground.opacity(0.12))
    }

    private var padBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(theme.terminalForeground.opacity(0.08))
    }

    /// Grip lines down the middle of the scroll strip.
    private var ridges: some View {
        VStack(spacing: 7) {
            ForEach(0..<7, id: \.self) { _ in
                Capsule()
                    .frame(width: 16, height: 2)
            }
        }
        .opacity(0.25)
        .allowsHitTesting(false)
    }

    /// A bottom-row button; `filled: false` for one sharing a background.
    private func button(filled: Bool = true, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            label()
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if filled { buttonBackground }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Usable while it starts too: what's done meanwhile waits for it.
    private var isUsable: Bool {
        switch remote.state {
        case .stopped, .starting, .ready: true
        case .unsupported, .failed: false
        }
    }

    @ViewBuilder
    private var status: some View {
        switch remote.state {
        case .stopped, .starting:
            EmptyView()

        case .ready where remote.needsAccessibility:
            Text("Nothing will happen on the Mac until it lets SSH control it: in System Settings → Privacy & Security, allow /usr/libexec/sshd-keygen-wrapper.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .allowsHitTesting(false)

        case .ready:
            EmptyView()

        case .unsupported(.system):
            message("The touchpad controls a Mac or a Linux computer. This machine is neither.")

        case .unsupported(.noPython):
            message("The touchpad needs Python 3 on this computer to control it.")

        case .unsupported(.noUinput):
            message("This computer won't let your account make a virtual mouse. Log in at the computer itself; if this still shows, install Steam's device rules (steam-devices).")

        case .failed(let error):
            VStack(spacing: 10) {
                message(error)
                Button("Try Again") { remote.start() }
                    .buttonStyle(.bordered)
                    .tint(theme.accent)
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .multilineTextAlignment(.center)
    }
}

/// The touch surface: a finger slides the pointer, a tap clicks, a double tap
/// double-clicks, a two-finger tap right-clicks, and touching and holding
/// before sliding drags.
private struct TouchpadSurface: UIViewRepresentable {
    let remote: RemoteComputer

    func makeUIView(context: Context) -> TouchpadView {
        TouchpadView(remote: remote)
    }

    func updateUIView(_ view: TouchpadView, context: Context) {
        view.remote = remote
    }
}

final class TouchpadView: UIView {
    var remote: RemoteComputer

    private var lastPanTranslation = CGPoint.zero
    private var lastDragLocation = CGPoint.zero
    private let clickFeedback = UIImpactFeedbackGenerator(style: .light)
    private let dragFeedback = UIImpactFeedbackGenerator(style: .medium)

    init(remote: RemoteComputer) {
        self.remote = remote
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityLabel = "Touchpad"
        accessibilityTraits = .allowsDirectInteraction

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: doubleTap)
        addGestureRecognizer(tap)

        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped))
        twoFingerTap.numberOfTouchesRequired = 2
        addGestureRecognizer(twoFingerTap)

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.35
        addGestureRecognizer(hold)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Faster slides go further, like a trackpad's acceleration: twice the
    /// finger's distance when slow, up to five and a half times when quick.
    private func gain(forSpeed speed: CGFloat) -> CGFloat {
        2 + min(speed / 400, 3.5)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            lastPanTranslation = .zero
            fallthrough
        case .changed:
            let translation = pan.translation(in: self)
            let dx = translation.x - lastPanTranslation.x
            let dy = translation.y - lastPanTranslation.y
            lastPanTranslation = translation
            let velocity = pan.velocity(in: self)
            let gain = gain(forSpeed: hypot(velocity.x, velocity.y))
            remote.move(dx: dx * gain, dy: dy * gain)
        default:
            break
        }
    }

    @objc private func tapped() {
        clickFeedback.impactOccurred()
        remote.click(.left)
    }

    @objc private func doubleTapped() {
        clickFeedback.impactOccurred()
        remote.click(.double)
    }

    @objc private func twoFingerTapped() {
        clickFeedback.impactOccurred()
        remote.click(.right)
    }

    /// Dragging moves without acceleration, so what's held lands where it's aimed.
    @objc private func held(_ hold: UILongPressGestureRecognizer) {
        let location = hold.location(in: self)
        switch hold.state {
        case .began:
            dragFeedback.impactOccurred()
            lastDragLocation = location
            remote.beginDrag()
        case .changed:
            let dx = location.x - lastDragLocation.x
            let dy = location.y - lastDragLocation.y
            lastDragLocation = location
            remote.move(dx: dx * 2, dy: dy * 2)
        case .ended, .cancelled, .failed:
            remote.endDrag()
        default:
            break
        }
    }
}

/// The strip beside the touchpad that scrolls, for a thumb: like a laptop
/// touchpad's edge, sliding down goes down the page. Like a trackpad, it
/// scrolls a little less than the thumb moves, about as far when it moves
/// fast; a quick flick glides on briefly. A light tick marks each stretch
/// scrolled.
private struct ScrollStrip: UIViewRepresentable {
    let remote: RemoteComputer

    func makeUIView(context: Context) -> ScrollStripView {
        ScrollStripView(remote: remote)
    }

    func updateUIView(_ view: ScrollStripView, context: Context) {
        view.remote = remote
    }
}

final class ScrollStripView: UIView {
    var remote: RemoteComputer

    private var lastTranslation: CGFloat = 0
    /// How fast the thumb slid, in points per second.
    private var speed: CGFloat = 0
    /// Points per second still to scroll after a flick.
    private var glide: CGFloat = 0
    private var glideLink: CADisplayLink?
    private var sinceTick: CGFloat = 0
    private let tick = UISelectionFeedbackGenerator()

    private static let tickDistance: CGFloat = 60
    /// Flicks slower than this just stop.
    private static let glideThreshold: CGFloat = 700

    init(remote: RemoteComputer) {
        self.remote = remote
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Scroll"
        accessibilityTraits = .adjustable

        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        // A touch stops a glide, as on the phone.
        let touch = UILongPressGestureRecognizer(target: self, action: #selector(touched))
        touch.minimumPressDuration = 0
        touch.cancelsTouchesInView = false
        touch.delegate = self
        addGestureRecognizer(touch)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopGliding()
        }
    }

    override func accessibilityIncrement() {
        scroll(by: -60)
    }

    override func accessibilityDecrement() {
        scroll(by: 60)
    }

    /// A bit under the thumb's distance at its usual pace, up to about as
    /// far when it's quick.
    private var gain: CGFloat {
        0.6 + min(max(speed - 300, 0) / 1500, 0.6)
    }

    /// Slides down the strip by `distance` points (negative is up).
    private func scroll(by distance: CGFloat) {
        // Down the page is the content moving up.
        remote.scroll(dx: 0, dy: -distance * gain)
        sinceTick += abs(distance)
        if sinceTick >= Self.tickDistance {
            sinceTick = 0
            tick.selectionChanged()
        }
    }

    @objc private func touched(_ touch: UILongPressGestureRecognizer) {
        if touch.state == .began {
            stopGliding()
        }
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            stopGliding()
            lastTranslation = 0
            tick.prepare()
            fallthrough
        case .changed:
            let translation = pan.translation(in: self).y
            speed = abs(pan.velocity(in: self).y)
            scroll(by: translation - lastTranslation)
            lastTranslation = translation
        case .ended:
            let velocity = pan.velocity(in: self).y
            if abs(velocity) > Self.glideThreshold {
                startGliding(velocity * 0.35)
            }
        default:
            break
        }
    }

    private func startGliding(_ velocity: CGFloat) {
        glide = velocity
        let link = CADisplayLink(target: self, selector: #selector(glided))
        link.add(to: .main, forMode: .common)
        glideLink = link
    }

    @objc private func glided(_ link: CADisplayLink) {
        let elapsed = CGFloat(link.targetTimestamp - link.timestamp)
        speed = abs(glide)
        scroll(by: glide * elapsed)
        // Slows faster than a phone's scrolling, so it doesn't run away.
        glide *= pow(0.995, elapsed * 1000)
        if abs(glide) < 60 {
            stopGliding()
        }
    }

    private func stopGliding() {
        glideLink?.invalidate()
        glideLink = nil
        glide = 0
        speed = 0
    }
}

extension ScrollStripView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
