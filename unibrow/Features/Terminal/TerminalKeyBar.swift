import UIKit
import SwiftTerm

/// Replaces SwiftTerm's built-in keyboard accessory row with a cleaner one:
/// borderless text keys (esc, tab, ctrl, alt), triangle arrow keys that
/// auto-repeat while held, a tile on the left that hides the keyboard, and
/// three joined tiles on the right, keyboard (a terminal icon), snippets and
/// touchpad, with the one showing lit (like the bar under the terminal while the keyboard is
/// hidden). When the keys don't fit between the tiles they scroll sideways,
/// starting at the right end (the arrows), faded at the edge that has more. Sits on a theme-colored panel with
/// rounded top corners.
///
/// While the keyboard types on the Mac (see `RemoteComputer`), the keys press the
/// Mac's keys instead, ctrl and alt hold the Mac's ⌃ and ⌥, a cmd key shows
/// for ⌘, and the touchpad tile stays lit just as on the touchpad (it goes
/// back to the touchpad; the keyboard tile goes back to the shell). With the touchpad showing, the keys
/// are hidden (they'd type into the shell).
final class TerminalKeyBar: UIInputView, UIInputViewAudioFeedback, UIScrollViewDelegate {
    private weak var terminalView: TerminalView?

    private var ctrlButton: UIButton!
    private var altButton: UIButton!
    private var commandButton: UIButton!
    private var keyboardButton: UIButton!
    private var snippetsButton: UIButton!
    private var touchpadButton: UIButton!
    private var keyStack: UIStackView!
    /// Holds the keys' scroll view; its mask fades the edge with more keys past it.
    private let keyArea = UIView()
    private let keyScroll = UIScrollView()
    private let keyFade = CAGradientLayer()
    /// The keys' width and the space for them at the last layout.
    private var lastKeyWidths = CGSize.zero
    /// Keyboard, snippets and touchpad, joined.
    private let switcher = UIView()
    private var segmentDividers: [UIView] = []

    /// Called by the right-hand tiles, to show the keyboard (typing in the
    /// shell), the snippets panel or the touchpad in the keyboard's place.
    var onShowKeyboard: (() -> Void)?
    var onShowSnippets: (() -> Void)?
    var onShowTouchpad: (() -> Void)?
    /// While typing on the Mac: a key pressed, and a modifier switched on or off.
    var onMacKey: ((Int) -> Void)?
    var onToggleMacModifier: ((MacModifiers) -> Void)?

    private var mode = TerminalKeyboardController.InputMode.keyboard
    private var typesOnMac: Bool { mode == .macKeyboard }
    private var macModifiers: MacModifiers = []

    private var repeatTimer: Timer?

    /// Fill for ctrl/alt while they're switched on (the app theme's accent).
    var accentColor: UIColor = .systemBlue {
        didSet { restyleKeys() }
    }

    /// The bar's panel color and key color (from the app theme).
    var barColor: UIColor = .secondarySystemBackground {
        didSet { backgroundView.backgroundColor = barColor }
    }
    var keyColor: UIColor = .label {
        didSet { restyleKeys() }
    }

    private let backgroundView = UIView()
    private var plainKeys: [UIButton] = []
    private var tileKeys: [UIButton] = []
    private var repeatDelayTask: Task<Void, Never>?

    private static let barHeight: CGFloat = 46
    private static let tileWidth: CGFloat = 40
    /// Each of the joined keyboard, snippets and touchpad tiles.
    private static let segmentWidth: CGFloat = 46
    /// The narrowest a key gets, so each stays an easy tap.
    private static let minKeyWidth: CGFloat = 30
    /// How far the fade reaches in from an edge with more keys past it.
    private static let fadeWidth: CGFloat = 18

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
        super.init(
            frame: CGRect(x: 0, y: 0, width: 0, height: Self.barHeight),
            inputViewStyle: .default
        )
        autoresizingMask = .flexibleWidth
        allowsSelfSizing = true
        backgroundColor = .clear

        // The panel behind the keys, with rounded top corners; the corners show the terminal behind.
        backgroundView.backgroundColor = barColor
        backgroundView.layer.cornerRadius = 16
        backgroundView.layer.cornerCurve = .continuous
        backgroundView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        backgroundView.frame = bounds
        backgroundView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(backgroundView)

        buildUI()

        // SwiftTerm clears ctrl/alt after the next keystroke; keep the buttons in sync.
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshModifierButtons),
                           name: .terminalViewControlModifierReset, object: terminalView)
        center.addObserver(self, selector: #selector(refreshModifierButtons),
                           name: .terminalViewMetaModifierReset, object: terminalView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.barHeight)
    }

    var enableInputClicksWhenVisible: Bool { true }

    // MARK: - Layout

    private func buildUI() {
        ctrlButton = makeTextKey("ctrl", action: #selector(toggleCtrl))
        altButton = makeTextKey("alt", action: #selector(toggleAlt))
        commandButton = makeTextKey("cmd", action: #selector(toggleCommand))
        commandButton.accessibilityLabel = "Command"
        commandButton.isHidden = true

        let keys: [UIView] = [
            makeTextKey("esc", action: #selector(sendEsc)),
            makeTextKey("tab", action: #selector(sendTab)),
            ctrlButton,
            altButton,
            commandButton,
            makeArrowKey("arrowtriangle.left.fill", action: #selector(arrowLeft)),
            makeArrowKey("arrowtriangle.up.fill", action: #selector(arrowUp)),
            makeArrowKey("arrowtriangle.down.fill", action: #selector(arrowDown)),
            makeArrowKey("arrowtriangle.right.fill", action: #selector(arrowRight)),
        ]

        // Spread across the space when they fit; at their own widths, and
        // scrolling, when they don't.
        keyStack = UIStackView(arrangedSubviews: keys)
        keyStack.axis = .horizontal
        keyStack.distribution = .equalSpacing
        keyStack.alignment = .fill
        keyStack.spacing = 2
        keyStack.translatesAutoresizingMaskIntoConstraints = false
        for key in keys {
            key.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minKeyWidth).isActive = true
        }

        keyScroll.showsHorizontalScrollIndicator = false
        keyScroll.showsVerticalScrollIndicator = false
        keyScroll.alwaysBounceVertical = false
        keyScroll.delegate = self
        keyScroll.translatesAutoresizingMaskIntoConstraints = false
        keyScroll.addSubview(keyStack)
        keyArea.addSubview(keyScroll)
        keyFade.startPoint = CGPoint(x: 0, y: 0.5)
        keyFade.endPoint = CGPoint(x: 1, y: 0.5)
        keyArea.layer.mask = keyFade

        let fillWidth = keyStack.widthAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.widthAnchor)
        fillWidth.priority = .defaultLow
        NSLayoutConstraint.activate([
            keyScroll.leadingAnchor.constraint(equalTo: keyArea.leadingAnchor),
            keyScroll.trailingAnchor.constraint(equalTo: keyArea.trailingAnchor),
            keyScroll.topAnchor.constraint(equalTo: keyArea.topAnchor),
            keyScroll.bottomAnchor.constraint(equalTo: keyArea.bottomAnchor),
            keyStack.leadingAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.leadingAnchor),
            keyStack.trailingAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.trailingAnchor),
            keyStack.topAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.topAnchor),
            keyStack.bottomAnchor.constraint(equalTo: keyScroll.contentLayoutGuide.bottomAnchor),
            keyStack.heightAnchor.constraint(equalTo: keyScroll.frameLayoutGuide.heightAnchor),
            keyStack.widthAnchor.constraint(greaterThanOrEqualTo: keyScroll.frameLayoutGuide.widthAnchor),
            fillWidth,
        ])

        keyboardButton = makeSegment(
            symbol: "apple.terminal",
            accessibilityLabel: "Keyboard",
            action: #selector(showKeyboardTapped)
        )
        snippetsButton = makeSegment(
            symbol: "curlybraces",
            accessibilityLabel: "Snippets",
            action: #selector(showSnippetsTapped)
        )
        touchpadButton = makeSegment(
            symbol: "computermouse",
            accessibilityLabel: "Touchpad",
            action: #selector(showTouchpadTapped)
        )
        // One control, split by full-height lines (like the touchpad's L and R).
        let segments = UIStackView(arrangedSubviews: [
            keyboardButton, makeSegmentDivider(), snippetsButton, makeSegmentDivider(), touchpadButton,
        ])
        segments.axis = .horizontal
        segments.alignment = .fill
        segments.translatesAutoresizingMaskIntoConstraints = false
        switcher.layer.cornerRadius = 10
        switcher.layer.cornerCurve = .continuous
        switcher.clipsToBounds = true
        switcher.addSubview(segments)
        let dismissButton = makeTileKey(
            symbol: "chevron.down",
            accessibilityLabel: "Hide Keyboard",
            action: #selector(dismissKeyboard)
        )

        let row = UIStackView(arrangedSubviews: [dismissButton, keyArea, switcher])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            keyArea.heightAnchor.constraint(equalTo: row.heightAnchor),
            switcher.heightAnchor.constraint(equalTo: row.heightAnchor),
            segments.leadingAnchor.constraint(equalTo: switcher.leadingAnchor),
            segments.trailingAnchor.constraint(equalTo: switcher.trailingAnchor),
            segments.topAnchor.constraint(equalTo: switcher.topAnchor),
            segments.bottomAnchor.constraint(equalTo: switcher.bottomAnchor),
            keyboardButton.widthAnchor.constraint(equalToConstant: Self.segmentWidth),
            snippetsButton.widthAnchor.constraint(equalToConstant: Self.segmentWidth),
            touchpadButton.widthAnchor.constraint(equalToConstant: Self.segmentWidth),
            dismissButton.widthAnchor.constraint(equalToConstant: Self.tileWidth),
            dismissButton.heightAnchor.constraint(equalTo: row.heightAnchor),
        ])
        styleTiles()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        keyArea.layoutIfNeeded()
        keyScroll.layoutIfNeeded()
        // Only scrolls when the keys don't fit; a scroll view that can't
        // scroll doesn't hold back the keys' touch-downs.
        keyScroll.isScrollEnabled = keyScroll.contentSize.width > keyScroll.bounds.width + 0.5
        // Starts at the right end, with the arrows showing, and goes back
        // there when the keys change (cmd while typing on the Mac) or the
        // space does.
        let widths = CGSize(width: keyScroll.contentSize.width, height: keyScroll.bounds.width)
        if widths != lastKeyWidths {
            lastKeyWidths = widths
            keyScroll.contentOffset.x = max(0, widths.width - widths.height)
        }
        updateKeyFade()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateKeyFade()
    }

    /// Fades the keys out at an edge only while there are more keys past it.
    private func updateKeyFade() {
        let bounds = keyArea.bounds
        guard bounds.width > 0 else { return }
        let offset = keyScroll.contentOffset.x
        let morePast = keyScroll.contentSize.width - keyScroll.bounds.width - offset
        let fade = min(0.5, Self.fadeWidth / bounds.width)
        let opaque = UIColor.black.cgColor
        let clear = UIColor.clear.cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        keyFade.frame = bounds
        keyFade.colors = [offset > 0.5 ? clear : opaque, opaque, opaque, morePast > 0.5 ? clear : opaque]
        keyFade.locations = [0, NSNumber(value: fade), NSNumber(value: 1 - fade), 1]
        CATransaction.commit()
    }

    private func makeTextKey(_ title: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.attributedTitle = Self.keyTitle(title)
        config.baseForegroundColor = keyColor
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        config.titleLineBreakMode = .byClipping
        config.background.cornerRadius = 8

        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchDown)
        plainKeys.append(button)
        return button
    }

    private static func keyTitle(_ title: String) -> AttributedString {
        AttributedString(
            title,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .regular)])
        )
    }

    private func makeArrowKey(_ symbol: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        config.baseForegroundColor = keyColor
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)

        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchDown)
        button.addTarget(self, action: #selector(stopRepeating), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        plainKeys.append(button)
        return button
    }

    private func makeTileKey(symbol: String, accessibilityLabel: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: symbol)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        config.baseForegroundColor = keyColor
        config.baseBackgroundColor = keyColor.withAlphaComponent(0.12)
        config.background.cornerRadius = 10

        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchUpInside)
        button.accessibilityLabel = accessibilityLabel
        tileKeys.append(button)
        return button
    }

    private func makeSegment(symbol: String, accessibilityLabel: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: symbol)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        config.background.cornerRadius = 0

        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchUpInside)
        button.accessibilityLabel = accessibilityLabel
        return button
    }

    private func makeSegmentDivider() -> UIView {
        let divider = UIView()
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        segmentDividers.append(divider)
        return divider
    }

    /// Lights the tile of what's showing in the keyboard's place. While
    /// typing on the Mac, the touchpad tile stays lit and the modifier keys
    /// are the Mac's.
    func setInputMode(_ newMode: TerminalKeyboardController.InputMode) {
        let wasOnMac = typesOnMac
        mode = newMode

        // Faded rather than removed, so the tiles keep their places.
        let onTouchpad = mode == .touchpad
        if onTouchpad { stopRepeating() }
        keyArea.alpha = onTouchpad ? 0 : 1
        keyArea.isUserInteractionEnabled = !onTouchpad
        keyArea.accessibilityElementsHidden = onTouchpad

        if typesOnMac != wasOnMac {
            stopRepeating()
            ctrlButton.accessibilityLabel = typesOnMac ? "Control" : nil
            altButton.accessibilityLabel = typesOnMac ? "Option" : nil
            commandButton.isHidden = !typesOnMac
            setNeedsLayout()
        }
        restyleKeys()
    }

    /// The Mac modifiers switched on, shown lit while typing on the Mac.
    func setMacModifiers(_ modifiers: MacModifiers) {
        macModifiers = modifiers
        refreshModifierButtons()
    }

    /// The joined tiles, with the one for what's showing tinted in the accent
    /// (as in the bar under the terminal). Typing on the Mac counts as the
    /// touchpad's, so going from the touchpad to its keyboard leaves the
    /// touchpad tile as it was.
    private func styleTiles() {
        guard keyboardButton != nil else { return }
        switcher.backgroundColor = keyColor.withAlphaComponent(0.12)
        for divider in segmentDividers {
            divider.backgroundColor = keyColor.withAlphaComponent(0.15)
        }
        let fill = accentColor.resolvedColor(with: traitCollection)
        let tiles: [(UIButton, TerminalKeyboardController.InputMode)] = [
            (keyboardButton, .keyboard), (snippetsButton, .snippets), (touchpadButton, .touchpad),
        ]
        for (button, tileMode) in tiles {
            let isSelected = mode == tileMode || (typesOnMac && tileMode == .touchpad)
            button.configuration?.baseForegroundColor = isSelected ? fill : keyColor
            button.configuration?.baseBackgroundColor = isSelected ? fill.withAlphaComponent(0.25) : .clear
            button.accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
        touchpadButton.accessibilityValue = typesOnMac ? "Typing on the computer" : nil
    }

    private func restyleKeys() {
        for button in plainKeys {
            button.configuration?.baseForegroundColor = keyColor
        }
        for button in tileKeys {
            button.configuration?.baseForegroundColor = keyColor
            button.configuration?.baseBackgroundColor = keyColor.withAlphaComponent(0.12)
        }
        styleTiles()
        refreshModifierButtons()
    }

    // MARK: - Modifier state

    @objc private func refreshModifierButtons() {
        guard ctrlButton != nil else { return }
        if typesOnMac {
            setActive(ctrlButton, macModifiers.contains(.control))
            setActive(altButton, macModifiers.contains(.option))
            setActive(commandButton, macModifiers.contains(.command))
        } else {
            setActive(ctrlButton, terminalView?.controlModifier ?? false)
            setActive(altButton, terminalView?.metaModifier ?? false)
            setActive(commandButton, false)
        }
    }

    private func setActive(_ button: UIButton, _ isActive: Bool) {
        guard var config = button.configuration else { return }
        // Mono's accent is black/white, so pick the text color that contrasts with it.
        let fill = accentColor.resolvedColor(with: traitCollection)
        config.baseForegroundColor = isActive ? fill.contrastingTextColor : keyColor
        config.background.backgroundColor = isActive ? fill : .clear
        button.configuration = config
    }

    // MARK: - Actions

    private func click() {
        UIDevice.current.playInputClick()
    }

    @objc private func sendEsc() {
        click()
        if typesOnMac {
            onMacKey?(MacKeyCode.escape)
        } else {
            terminalView?.send([0x1b])
        }
    }

    @objc private func sendTab() {
        click()
        if typesOnMac {
            onMacKey?(MacKeyCode.tab)
        } else {
            terminalView?.send([0x09])
        }
    }

    @objc private func toggleCtrl() {
        click()
        if typesOnMac {
            onToggleMacModifier?(.control)
            return
        }
        guard let terminalView else { return }
        terminalView.controlModifier.toggle()
        refreshModifierButtons()
    }

    @objc private func toggleAlt() {
        click()
        if typesOnMac {
            onToggleMacModifier?(.option)
            return
        }
        guard let terminalView else { return }
        terminalView.metaModifier.toggle()
        refreshModifierButtons()
    }

    @objc private func toggleCommand() {
        click()
        onToggleMacModifier?(.command)
    }

    @objc private func arrowLeft() { arrow(MacKeyCode.left) { $0.sendKeyLeft() } }
    @objc private func arrowRight() { arrow(MacKeyCode.right) { $0.sendKeyRight() } }
    @objc private func arrowUp() { arrow(MacKeyCode.up) { $0.sendKeyUp() } }
    @objc private func arrowDown() { arrow(MacKeyCode.down) { $0.sendKeyDown() } }

    private func arrow(_ macKey: Int, terminal: @escaping (TerminalView) -> Void) {
        if typesOnMac {
            startRepeating { [weak self] _ in self?.onMacKey?(macKey) }
        } else {
            startRepeating(terminal)
        }
    }

    /// Sends the key once, then repeats it while the finger stays down.
    private func startRepeating(_ key: @escaping (TerminalView) -> Void) {
        stopRepeating()
        guard let terminalView else { return }
        click()
        key(terminalView)

        repeatDelayTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard let self, !Task.isCancelled else { return }
            self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let terminalView = self?.terminalView else { return }
                    key(terminalView)
                }
            }
        }
    }

    @objc private func stopRepeating() {
        repeatDelayTask?.cancel()
        repeatDelayTask = nil
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    @objc private func showKeyboardTapped() {
        click()
        guard mode != .keyboard else { return }
        onShowKeyboard?()
    }

    @objc private func showSnippetsTapped() {
        click()
        guard mode != .snippets else { return }
        onShowSnippets?()
    }

    /// From typing on the Mac too, back to the touchpad.
    @objc private func showTouchpadTapped() {
        click()
        guard mode != .touchpad else { return }
        onShowTouchpad?()
    }

    @objc private func dismissKeyboard() {
        stopRepeating()
        _ = terminalView?.resignFirstResponder()
    }
}

private extension UIColor {
    /// Black or white, whichever reads better on top of this color.
    var contrastingTextColor: UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.6 ? .black : .white
    }
}
