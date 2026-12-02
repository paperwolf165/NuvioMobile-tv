import SwiftUI
import UIKit

/// Android `containerFocusRequester`: a focusable full-screen surface that
/// owns focus while the player chrome is hidden, so remote presses reach the
/// player instead of falling through to the screen underneath the player
/// (the stream list), which used to pick another source on select.
struct PlayerInputSurface: UIViewRepresentable {
    let onPress: (UIPress.PressType?) -> Void

    func makeUIView(context: Context) -> PlayerInputSurfaceView {
        let view = PlayerInputSurfaceView()
        view.onPress = onPress
        return view
    }

    func updateUIView(_ view: PlayerInputSurfaceView, context: Context) {
        view.onPress = onPress
    }
}

final class PlayerInputSurfaceView: UIView {
    var onPress: ((UIPress.PressType?) -> Void)?

    override var canBecomeFocused: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "Video"
        accessibilityHint = "Press select to pause or play, swipe to show the controls"
        let pan = UIPanGestureRecognizer(target: self, action: #selector(touched))
        pan.cancelsTouchesInView = false
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Handled here: arrows and select. Menu and play/pause continue up the
    /// chain (dismissal and the system media command respectively).
    private static let handled: Set<UIPress.PressType> = [
        .upArrow, .downArrow, .leftArrow, .rightArrow, .select,
    ]

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard let press = presses.first(where: { Self.handled.contains($0.type) }) else {
            return super.pressesBegan(presses, with: event)
        }
        onPress?(press.type)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { Self.handled.contains($0.type) }) else {
            return super.pressesEnded(presses, with: event)
        }
    }

    @objc private func touched(_ gesture: UIPanGestureRecognizer) {
        // A deliberate swipe on the touch surface reveals the controls.
        guard gesture.state == .ended else { return }
        let travel = gesture.translation(in: self)
        guard max(abs(travel.x), abs(travel.y)) > 40 else { return }
        onPress?(nil)
    }
}
