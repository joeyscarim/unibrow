import UIKit
import SwiftTerm

/// Replaces SwiftTerm's built-in keyboard accessory row with a cleaner one:
/// borderless text keys (esc, tab, ctrl, alt), triangle arrow keys that
/// auto-repeat while held, a tile on the left that hides the keyboard, and
/// tiles on the right that switch to the snippets panel and the touchpad. Sits on a theme-colored panel with rounded top corners.
///
/// While the keyboard types on the Mac (see `RemoteMac`), the keys press the
/// Mac's keys instead, ctrl and alt hold the Mac's ⌃ and ⌥, and a ⌘ tile
/// takes the snippets tile's place (snippets go to the shell). With the touchpad
/// showing, the keys are hidden (they'd type into the shell), and the touchpad tile shows a terminal, for back to the shell.
final class TerminalKeyBar: UIInputView, UIInputViewAudioFeedback {
    private weak var terminalView: TerminalView?

    private var ctrlButton: UIButton!
    private var altButton: UIButton!
    private var commandButton: UIButton!
    private var snippetsButton: UIButton!
    private var touchpadButton: UIButton!
    private var keyStack: UIStackView!

    /// Called by the snippets tile; the keyboard controller swaps keyboard ↔ snippets panel.
    var onToggleSnippets: (() -> Void)?
    /// Called by the mouse tile; the keyboard controller swaps keyboard ↔ touchpad.
    var onToggleTouchpad: (() -> Void)?
    /// While typing on the Mac: a key pressed, and a modifier switched on or off.
    var onMacKey: ((Int) -> Void)?
    var onToggleMacModifier: ((MacModifiers) -> Void)?

    private var typesOnMac = false
    private var macModifiers: MacModifiers = []

    private var repeatTimer: Timer?

    /// Fill for ctrl/alt while they're switched on (the app theme's accent).
    var accentColor: UIColor = .systemBlue {
        didSet { refreshModifierButtons() }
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
        commandButton = makeTileKey(
            symbol: "command",
            accessibilityLabel: "Command",
            action: #selector(toggleCommand)
        )
        commandButton.isHidden = true

        let keys: [UIView] = [
            makeTextKey("esc", action: #selector(sendEsc)),
            makeTextKey("tab", action: #selector(sendTab)),
            ctrlButton,
            altButton,
            makeArrowKey("arrowtriangle.left.fill", action: #selector(arrowLeft)),
            makeArrowKey("arrowtriangle.up.fill", action: #selector(arrowUp)),
            makeArrowKey("arrowtriangle.down.fill", action: #selector(arrowDown)),
            makeArrowKey("arrowtriangle.right.fill", action: #selector(arrowRight)),
        ]

        keyStack = UIStackView(arrangedSubviews: keys)
        keyStack.axis = .horizontal
        keyStack.distribution = .fillEqually
        keyStack.alignment = .fill

        snippetsButton = makeTileKey(
            symbol: "curlybraces",
            accessibilityLabel: "Snippets",
            action: #selector(toggleSnippets)
        )
        touchpadButton = makeTileKey(
            symbol: "computermouse",
            accessibilityLabel: "Touchpad",
            action: #selector(toggleTouchpad)
        )
        let dismissButton = makeTileKey(
            symbol: "chevron.down",
            accessibilityLabel: "Hide Keyboard",
            action: #selector(dismissKeyboard)
        )

        let row = UIStackView(arrangedSubviews: [dismissButton, keyStack, snippetsButton, commandButton, touchpadButton])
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
            keyStack.heightAnchor.constraint(equalTo: row.heightAnchor),
            snippetsButton.widthAnchor.constraint(equalToConstant: Self.tileWidth),
            snippetsButton.heightAnchor.constraint(equalTo: row.heightAnchor),
            commandButton.widthAnchor.constraint(equalToConstant: Self.tileWidth),
            commandButton.heightAnchor.constraint(equalTo: row.heightAnchor),
            touchpadButton.widthAnchor.constraint(equalToConstant: Self.tileWidth),
            touchpadButton.heightAnchor.constraint(equalTo: row.heightAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: Self.tileWidth),
            dismissButton.heightAnchor.constraint(equalTo: row.heightAnchor),
        ])
    }

    private func makeTextKey(_ title: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.attributedTitle = Self.keyTitle(title)
        config.baseForegroundColor = keyColor
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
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

    /// Shows "back to the keyboard" on the tile of the panel that's open
    /// (snippets or the touchpad), and each tile's own panel otherwise. While
    /// typing on the Mac, the touchpad tile is lit (it goes back to the
    /// touchpad) and the modifier keys are the Mac's.
    func setInputMode(_ mode: TerminalKeyboardController.InputMode) {
        setTile(snippetsButton, showingKeyboard: mode == .snippets, symbol: "curlybraces", label: "Snippets")
        setTile(touchpadButton, showingKeyboard: mode == .touchpad, symbol: "computermouse", label: "Touchpad")
        touchpadButton.accessibilityValue = mode == .macKeyboard ? "Typing on the Mac" : nil

        // Faded rather than removed, so the tiles keep their places.
        let onTouchpad = mode == .touchpad
        if onTouchpad { stopRepeating() }
        keyStack.alpha = onTouchpad ? 0 : 1
        keyStack.isUserInteractionEnabled = !onTouchpad
        keyStack.accessibilityElementsHidden = onTouchpad

        let onMac = mode == .macKeyboard
        guard onMac != typesOnMac else { return }
        typesOnMac = onMac
        stopRepeating()
        ctrlButton.accessibilityLabel = onMac ? "Control" : nil
        altButton.accessibilityLabel = onMac ? "Option" : nil
        commandButton.isHidden = !onMac
        snippetsButton.isHidden = onMac
        restyleKeys()
    }

    /// The Mac modifiers switched on, shown lit while typing on the Mac.
    func setMacModifiers(_ modifiers: MacModifiers) {
        macModifiers = modifiers
        refreshModifierButtons()
    }

    /// "Back to the keyboard" shows as a keyboard, except from the touchpad,
    /// whose own keyboard button types on the Mac: there it's a terminal.
    private func setTile(_ button: UIButton, showingKeyboard: Bool, symbol: String, label: String) {
        guard var config = button.configuration else { return }
        let backToShell = showingKeyboard && button === touchpadButton
        config.image = UIImage(systemName: backToShell ? "apple.terminal" : showingKeyboard ? "keyboard" : symbol)
        button.configuration = config
        button.accessibilityLabel = backToShell ? "Terminal Keyboard" : showingKeyboard ? "Keyboard" : label
    }

    private func restyleKeys() {
        for button in plainKeys {
            button.configuration?.baseForegroundColor = keyColor
        }
        for button in tileKeys {
            button.configuration?.baseForegroundColor = keyColor
            button.configuration?.baseBackgroundColor = keyColor.withAlphaComponent(0.12)
        }
        if typesOnMac {
            let fill = accentColor.resolvedColor(with: traitCollection)
            touchpadButton.configuration?.baseForegroundColor = fill.contrastingTextColor
            touchpadButton.configuration?.baseBackgroundColor = fill
        }
        refreshModifierButtons()
    }

    // MARK: - Modifier state

    @objc private func refreshModifierButtons() {
        guard ctrlButton != nil else { return }
        if typesOnMac {
            setActive(ctrlButton, macModifiers.contains(.control))
            setActive(altButton, macModifiers.contains(.option))
            setTileActive(commandButton, macModifiers.contains(.command))
        } else {
            setActive(ctrlButton, terminalView?.controlModifier ?? false)
            setActive(altButton, terminalView?.metaModifier ?? false)
            setTileActive(commandButton, false)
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

    private func setTileActive(_ button: UIButton, _ isActive: Bool) {
        let fill = accentColor.resolvedColor(with: traitCollection)
        button.configuration?.baseForegroundColor = isActive ? fill.contrastingTextColor : keyColor
        button.configuration?.baseBackgroundColor = isActive ? fill : keyColor.withAlphaComponent(0.12)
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

    @objc private func toggleSnippets() {
        click()
        onToggleSnippets?()
    }

    @objc private func toggleTouchpad() {
        click()
        onToggleTouchpad?()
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
