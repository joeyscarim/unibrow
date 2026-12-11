import UIKit
import SwiftTerm

/// Replaces SwiftTerm's built-in keyboard accessory row with a cleaner one:
/// borderless text keys (esc, tab, ctrl, alt), triangle arrow keys that
/// auto-repeat while held, a tile on the left that hides the keyboard, and a
/// tile on the right that switches to the snippets panel. Sits on a theme-colored panel with rounded top corners.
final class TerminalKeyBar: UIInputView, UIInputViewAudioFeedback {
    private weak var terminalView: TerminalView?

    private var ctrlButton: UIButton!
    private var altButton: UIButton!
    private var snippetsButton: UIButton!

    /// Called by the snippets tile; the keyboard controller swaps keyboard ↔ snippets panel.
    var onToggleSnippets: (() -> Void)?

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

        let keyStack = UIStackView(arrangedSubviews: keys)
        keyStack.axis = .horizontal
        keyStack.distribution = .fillEqually
        keyStack.alignment = .fill

        snippetsButton = makeTileKey(
            symbol: "curlybraces",
            accessibilityLabel: "Snippets",
            action: #selector(toggleSnippets)
        )
        let dismissButton = makeTileKey(
            symbol: "keyboard.chevron.compact.down",
            accessibilityLabel: "Hide Keyboard",
            action: #selector(dismissKeyboard)
        )

        let row = UIStackView(arrangedSubviews: [dismissButton, keyStack, snippetsButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            keyStack.heightAnchor.constraint(equalTo: row.heightAnchor),
            snippetsButton.widthAnchor.constraint(equalToConstant: 44),
            snippetsButton.heightAnchor.constraint(equalTo: row.heightAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 44),
            dismissButton.heightAnchor.constraint(equalTo: row.heightAnchor),
        ])
    }

    private func makeTextKey(_ title: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.attributedTitle = AttributedString(
            title,
            attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .regular)])
        )
        config.baseForegroundColor = keyColor
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
        config.background.cornerRadius = 8

        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchDown)
        plainKeys.append(button)
        return button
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

    /// Swaps the snippets tile between "open snippets" and "back to the keyboard".
    func setShowingSnippets(_ showing: Bool) {
        guard var config = snippetsButton.configuration else { return }
        config.image = UIImage(systemName: showing ? "keyboard" : "curlybraces")
        snippetsButton.configuration = config
        snippetsButton.accessibilityLabel = showing ? "Keyboard" : "Snippets"
    }

    private func restyleKeys() {
        for button in plainKeys {
            button.configuration?.baseForegroundColor = keyColor
        }
        for button in tileKeys {
            button.configuration?.baseForegroundColor = keyColor
            button.configuration?.baseBackgroundColor = keyColor.withAlphaComponent(0.12)
        }
        refreshModifierButtons()
    }

    // MARK: - Modifier state

    @objc private func refreshModifierButtons() {
        guard ctrlButton != nil else { return }
        setActive(ctrlButton, terminalView?.controlModifier ?? false)
        setActive(altButton, terminalView?.metaModifier ?? false)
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
        terminalView?.send([0x1b])
    }

    @objc private func sendTab() {
        click()
        terminalView?.send([0x09])
    }

    @objc private func toggleCtrl() {
        click()
        guard let terminalView else { return }
        terminalView.controlModifier.toggle()
        refreshModifierButtons()
    }

    @objc private func toggleAlt() {
        click()
        guard let terminalView else { return }
        terminalView.metaModifier.toggle()
        refreshModifierButtons()
    }

    @objc private func arrowLeft() { startRepeating { $0.sendKeyLeft() } }
    @objc private func arrowRight() { startRepeating { $0.sendKeyRight() } }
    @objc private func arrowUp() { startRepeating { $0.sendKeyUp() } }
    @objc private func arrowDown() { startRepeating { $0.sendKeyDown() } }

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
