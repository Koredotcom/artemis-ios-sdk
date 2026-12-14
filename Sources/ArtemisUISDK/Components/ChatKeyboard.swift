import SwiftUI

#if canImport(UIKit)
    import UIKit
#endif

enum ChatKeyboard {
    /// Hide the keyboard by asking the app's focused input to resign.
    @MainActor static func dismiss() {
        #if canImport(UIKit)
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}

/// Hides the keyboard in the chat's own window, so the composer or a focused
/// form field resigns regardless of how the host app routes focus.
@MainActor final class ChatKeyboardDismisser {
    #if canImport(UIKit)
        weak var anchor: UIView?
    #endif

    func callAsFunction() {
        #if canImport(UIKit)
            if let window = anchor?.window {
                window.endEditing(true)
                return
            }
        #endif
        ChatKeyboard.dismiss()
    }
}

private struct ChatKeyboardDismisserKey: EnvironmentKey {
    static let defaultValue: ChatKeyboardDismisser? = nil
}

extension EnvironmentValues {
    var chatKeyboardDismisser: ChatKeyboardDismisser? {
        get { self[ChatKeyboardDismisserKey.self] }
        set { self[ChatKeyboardDismisserKey.self] = newValue }
    }
}

#if canImport(UIKit)
    /// An invisible view that tells the dismisser which window the chat is in.
    struct ChatKeyboardAnchor: UIViewRepresentable {
        let dismisser: ChatKeyboardDismisser

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            dismisser.anchor = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            dismisser.anchor = view
        }
    }
#endif

extension View {
    /// Hide the keyboard when this view is tapped. Gestures of views inside it,
    /// such as buttons, links, and text fields, take precedence and keep the keyboard.
    func dismissesChatKeyboardOnTap(_ dismisser: ChatKeyboardDismisser) -> some View {
        environment(\.chatKeyboardDismisser, dismisser)
            .contentShape(Rectangle())
            .onTapGesture { dismisser() }
    }

    /// Tell the dismisser which window this view is in. Attach it outside any
    /// scroll view, so the scroll view's own layout is unaffected.
    @ViewBuilder func chatKeyboardAnchor(_ dismisser: ChatKeyboardDismisser) -> some View {
        #if canImport(UIKit)
            background(ChatKeyboardAnchor(dismisser: dismisser).allowsHitTesting(false))
        #else
            self
        #endif
    }
}
