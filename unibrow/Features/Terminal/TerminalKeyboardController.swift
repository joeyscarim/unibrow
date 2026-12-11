import SwiftUI
import UIKit
import Combine
import SwiftTerm

/// Owns what sits in the keyboard area under the terminal: the regular keyboard
/// or the snippets panel, plus the key bar above both. Also tells SwiftUI whether
/// either is showing, so the session screen can offer a way to bring them back.
@MainActor
final class TerminalKeyboardController: ObservableObject {
    enum InputMode {
        case keyboard
        case snippets
    }

    @Published private(set) var isKeyboardVisible = false
    @Published private(set) var inputMode = InputMode.keyboard
    /// How far the keyboard area (key bar + keyboard or snippets panel) reaches up
    /// from the bottom of the screen; 0 when it's hidden.
    @Published private(set) var keyboardOverlap: CGFloat = 0

    /// Builds the snippets panel's SwiftUI content; set by the session screen.
    var makeSnippetPanel: (() -> AnyView)?

    private weak var terminalView: FocusTrackingTerminalView?
    private weak var keyBar: TerminalKeyBar?
    private var keyboardHeightObserver: NSObjectProtocol?

    /// Height of the last software keyboard seen (without the key bar), so the
    /// snippets panel can take exactly its place.
    private var lastKeyboardHeight: CGFloat = 290

    init() {
        keyboardHeightObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            MainActor.assumeIsolated {
                self?.recordKeyboardFrame(frame)
            }
        }
    }

    deinit {
        if let keyboardHeightObserver {
            NotificationCenter.default.removeObserver(keyboardHeightObserver)
        }
    }

    /// Creates the terminal view with its key bar, wired back to this controller.
    func makeTerminalView() -> TerminalView {
        let view = FocusTrackingTerminalView(frame: .zero)
        view.onFocusChange = { [weak self] in self?.focusChanged($0) }

        let keyBar = TerminalKeyBar(terminalView: view)
        keyBar.onToggleSnippets = { [weak self] in self?.toggleSnippets() }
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

    /// Puts away the keyboard or snippets panel (e.g. before a sheet opens).
    func hide() {
        _ = terminalView?.resignFirstResponder()
    }

    func toggleSnippets() {
        setInputMode(inputMode == .snippets ? .keyboard : .snippets)
    }

    private func setInputMode(_ mode: InputMode) {
        guard let terminalView else { return }

        if mode == .snippets {
            let content = makeSnippetPanel?() ?? AnyView(EmptyView())
            terminalView.inputView = SnippetPanelHostView(height: lastKeyboardHeight, content: content)
        } else {
            terminalView.inputView = nil
        }

        inputMode = mode
        keyBar?.setShowingSnippets(mode == .snippets)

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
            terminalView?.inputView = nil
            inputMode = .keyboard
            keyBar?.setShowingSnippets(false)
        }
    }

    private func recordKeyboardFrame(_ frame: CGRect) {
        let screenHeight = terminalView?.window?.screen.bounds.height ?? frame.maxY
        let overlap = max(0, screenHeight - frame.minY)
        if keyboardOverlap != overlap {
            keyboardOverlap = overlap
        }

        guard inputMode == .keyboard, isKeyboardVisible else { return }
        let height = frame.height - (keyBar?.intrinsicContentSize.height ?? 0)
        if height > 150 {
            lastKeyboardHeight = height
        }
    }
}

/// Hosts the SwiftUI snippets panel as the terminal's input view (in place of the keyboard).
final class SnippetPanelHostView: UIInputView {
    private let height: CGFloat
    private let hostingController: UIHostingController<AnyView>

    init(height: CGFloat, content: AnyView) {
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
