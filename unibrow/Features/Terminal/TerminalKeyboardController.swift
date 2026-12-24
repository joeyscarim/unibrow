import SwiftUI
import UIKit
import Combine
import SwiftTerm

/// Owns what sits in the keyboard area under the terminal: the regular keyboard,
/// the snippets panel or the touchpad, plus the key bar above them. The
/// keyboard can also type on the Mac the touchpad controls. Also tells SwiftUI whether
/// either is showing, so the session screen can offer a way to bring them back.
@MainActor
final class TerminalKeyboardController: ObservableObject {
    enum InputMode {
        case keyboard
        case snippets
        case touchpad
        /// The regular keyboard, typing on the Mac instead of in the terminal.
        case macKeyboard

        /// Whether the Mac is being controlled (by the touchpad or its keyboard).
        var controlsMac: Bool {
            self == .touchpad || self == .macKeyboard
        }
    }

    @Published private(set) var isKeyboardVisible = false
    @Published private(set) var inputMode = InputMode.keyboard
    /// How far the keyboard area (key bar + keyboard or snippets panel) reaches up
    /// from the bottom of the screen; 0 when it's hidden.
    @Published private(set) var keyboardOverlap: CGFloat = 0

    /// Builds the snippets panel's SwiftUI content; set by the session screen.
    var makeSnippetPanel: (() -> AnyView)?
    /// Builds the touchpad panel's SwiftUI content; set by the session screen.
    var makeTouchpadPanel: (() -> AnyView)?
    /// Called when the touchpad or the Mac keyboard shows (true) and when
    /// both have gone (false), so the session screen can start and stop
    /// controlling the Mac.
    var onControlsMacChange: ((Bool) -> Void)?
    /// Keys and text for the Mac, while the keyboard types on it.
    var onMacCommands: (([RemoteMacScript.Command]) -> Void)?

    /// The key bar's ⌃ ⌥ ⌘ for the Mac, for the next key.
    private var macModifiers: MacModifiers = [] {
        didSet { keyBar?.setMacModifiers(macModifiers) }
    }

    private weak var terminalView: FocusTrackingTerminalView?
    private weak var keyBar: TerminalKeyBar?
    private var keyboardObservers: [NSObjectProtocol] = []

    /// Height of the last software keyboard seen (without the key bar), so the
    /// snippets panel can take exactly its place.
    private var lastKeyboardHeight: CGFloat = 290

    init() {
        let center = NotificationCenter.default
        keyboardObservers = [
            center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                MainActor.assumeIsolated { self?.recordKeyboardFrame(frame) }
            },
            center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                MainActor.assumeIsolated { self?.recordKeyboardHeight(frame) }
            },
        ]
    }

    deinit {
        for observer in keyboardObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Creates the terminal view with its key bar, wired back to this controller.
    func makeTerminalView() -> TerminalView {
        let view = FocusTrackingTerminalView(frame: .zero)
        view.onFocusChange = { [weak self] in self?.focusChanged($0) }

        let keyBar = TerminalKeyBar(terminalView: view)
        keyBar.onToggleSnippets = { [weak self] in self?.toggleSnippets() }
        keyBar.onToggleTouchpad = { [weak self] in self?.toggleTouchpad() }
        keyBar.onMacKey = { [weak self] code in self?.pressMacKey(code) }
        keyBar.onToggleMacModifier = { [weak self] modifier in
            self?.macModifiers.formSymmetricDifference(modifier)
        }
        view.inputAccessoryView = keyBar

        self.terminalView = view
        self.keyBar = keyBar
        return view
    }

    func showKeyboard() {
        setInputMode(.keyboard)
    }

    func showSnippets() {
        setInputMode(.snippets)
    }

    func showTouchpad() {
        setInputMode(.touchpad)
    }

    func showMacKeyboard() {
        setInputMode(.macKeyboard)
    }

    /// What the terminal view would have sent the shell, while the keyboard
    /// types on the Mac. Returns false (and takes nothing) otherwise.
    func sendToMac(_ bytes: [UInt8]) -> Bool {
        guard inputMode == .macKeyboard else { return false }
        let commands = TerminalKeyTranslator.commands(for: bytes, modifiers: macModifiers)
        macModifiers = []
        onMacCommands?(commands)
        return true
    }

    private func pressMacKey(_ code: Int) {
        guard inputMode == .macKeyboard else { return }
        onMacCommands?([.key(code: code, modifiers: macModifiers, text: nil)])
        macModifiers = []
    }

    /// Puts away the keyboard or snippets panel (e.g. before a sheet opens).
    func hide() {
        _ = terminalView?.resignFirstResponder()
    }

    func toggleSnippets() {
        setInputMode(inputMode == .snippets ? .keyboard : .snippets)
    }

    /// From the touchpad back to the keyboard; from anything else (typing on
    /// the Mac included) to the touchpad.
    func toggleTouchpad() {
        setInputMode(inputMode == .touchpad ? .keyboard : .touchpad)
    }

    private func makePanelHost(_ content: AnyView) -> InputPanelHostView {
        InputPanelHostView(
            height: lastKeyboardHeight,
            content: content,
            outlineColor: (keyBar?.keyColor ?? .label).withAlphaComponent(0.18)
        )
    }

    private func setInputMode(_ mode: InputMode) {
        guard let terminalView else { return }

        switch mode {
        case .keyboard, .macKeyboard:
            terminalView.inputView = nil
        case .snippets:
            let content = makeSnippetPanel?() ?? AnyView(EmptyView())
            terminalView.inputView = makePanelHost(content)
        case .touchpad:
            let content = makeTouchpadPanel?() ?? AnyView(EmptyView())
            terminalView.inputView = makePanelHost(content)
        }

        let controlledMac = inputMode.controlsMac
        inputMode = mode
        macModifiers = []
        keyBar?.setInputMode(mode)
        if controlledMac != mode.controlsMac {
            onControlsMacChange?(mode.controlsMac)
        }

        if terminalView.isFirstResponder {
            UIView.performWithoutAnimation {
                terminalView.reloadInputViews()
            }
        } else {
            _ = terminalView.becomeFirstResponder()
        }
    }

    private func focusChanged(_ isFocused: Bool) {
        if isKeyboardVisible != isFocused {
            isKeyboardVisible = isFocused
        }
        // Next time the terminal is focused (e.g. tapping it), start from the keyboard.
        if !isFocused, inputMode != .keyboard {
            let controlledMac = inputMode.controlsMac
            terminalView?.inputView = nil
            inputMode = .keyboard
            macModifiers = []
            keyBar?.setInputMode(.keyboard)
            if controlledMac {
                onControlsMacChange?(false)
            }
        }
    }

    private func recordKeyboardFrame(_ frame: CGRect) {
        let screenHeight = terminalView?.window?.screen.bounds.height ?? frame.maxY
        let overlap = max(0, screenHeight - frame.minY)
        if keyboardOverlap != overlap {
            keyboardOverlap = overlap
        }
    }

    /// Once the keyboard has settled, goes by where the key bar actually is.
    /// Some frames (coming back from the background, say) leave the bar out:
    /// taken as they were, the bar color behind the keyboard's corners fell
    /// short of them, and panels came up a bar's height short.
    private func recordKeyboardHeight(_ frame: CGRect) {
        guard let keyBar, let window = keyBar.window else { return }
        let bar = window.convert(keyBar.convert(keyBar.bounds, to: window), to: window.screen.coordinateSpace)
        let barOnTop = abs(bar.minY - frame.minY) < 1
        let barLeftOut = abs(bar.maxY - frame.minY) < 1
        guard barOnTop || barLeftOut else { return }

        let screenHeight = window.screen.bounds.height
        let overlap = max(0, screenHeight - bar.minY)
        if keyboardOverlap != overlap {
            keyboardOverlap = overlap
        }

        // The keyboard's own height, under the bar.
        guard inputMode == .keyboard, isKeyboardVisible else { return }
        let height = frame.maxY - bar.maxY
        if height > 150 {
            lastKeyboardHeight = height
        }
    }
}

/// Hosts a SwiftUI panel (snippets or the touchpad) as the terminal's input view,
/// in place of the keyboard.
final class InputPanelHostView: UIInputView {
    private let height: CGFloat
    private let hostingController: UIHostingController<AnyView>
    /// A hairline along the top that curves down the sides, like the system
    /// keyboard's edge, between the panel and the key bar above.
    private let outline = CAShapeLayer()

    private static let cornerRadius: CGFloat = 26

    init(height: CGFloat, content: AnyView, outlineColor: UIColor) {
        self.height = height
        self.hostingController = UIHostingController(rootView: content)
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: height), inputViewStyle: .default)
        autoresizingMask = [.flexibleWidth]
        allowsSelfSizing = true

        let hosted = hostingController.view!
        hosted.backgroundColor = .clear
        hosted.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosted)
        NSLayoutConstraint.activate([
            hosted.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosted.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosted.topAnchor.constraint(equalTo: topAnchor),
            hosted.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        outline.fillColor = nil
        outline.strokeColor = outlineColor.cgColor
        outline.lineWidth = 0.5
        layer.addSublayer(outline)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = outline.lineWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let radius = Self.cornerRadius
        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addArc(withCenter: CGPoint(x: rect.minX + radius, y: rect.minY + radius), radius: radius,
                    startAngle: .pi, endAngle: .pi * 1.5, clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addArc(withCenter: CGPoint(x: rect.maxX - radius, y: rect.minY + radius), radius: radius,
                    startAngle: .pi * 1.5, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        outline.frame = bounds
        outline.path = path.cgPath
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height)
    }
}

/// SwiftTerm's `TerminalView`, reporting when it gains or loses first responder
/// (which is what shows and hides the keyboard).
final class FocusTrackingTerminalView: TerminalView {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        onFocusChange?(isFirstResponder)
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        onFocusChange?(isFirstResponder)
        return result
    }
}
