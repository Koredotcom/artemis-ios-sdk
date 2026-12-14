import SwiftUI

#if canImport(ArtemisSocketSDK)
    import ArtemisSocketSDK
#endif

/// The Chat | Voice switch under the header (Web SDK `.mode-toggle`).
struct ChatInteractionModeToggle: View {
    @Environment(\.chatStrings) private var strings
    let mode: ChatInteractionMode
    let theme: ChatTheme?
    let onSelect: (ChatInteractionMode) -> Void

    var body: some View {
        HStack(spacing: 4) {
            option(.chat, title: "Chat", label: "Chat mode", icon: "bubble.left.and.bubble.right.fill")
            option(.voice, title: "Voice", label: "Voice mode", icon: "mic.fill")
        }
        .padding(8)
        .background(surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func option(_ value: ChatInteractionMode, title: String, label: String, icon: String) -> some View {
        let selected = mode == value
        return Button {
            onSelect(value)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).accessibilityHidden(true)
                Text(strings(title)).font(.system(size: 13, weight: .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .foregroundStyle(selected ? accent : muted)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(background)
                        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var accent: Color { Color(hexString: theme?.primaryColor ?? "#0066FF") }
    private var muted: Color { Color(hexString: theme?.mutedTextColor ?? "#64748B") }
    private var surface: Color { Color(hexString: theme?.surfaceColor ?? "#F1F5F9") }
    private var background: Color { Color(hexString: theme?.backgroundColor ?? "#FFFFFF") }
}

/// The voice conversation panel (Web SDK `.voice-panel`): call button, status, the user's
/// recognised words, mute, and the agent's current activity.
struct VoiceConversationPanel: View {
    @Environment(\.chatStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: VoiceState
    let statusLabel: String
    let transcript: String
    let isMuted: Bool
    let activityText: String?
    let theme: ChatTheme?
    let onToggleCall: () -> Void
    let onToggleMute: () -> Void
    @State private var animating = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                callButton
                Text(statusLabel)
                    .font(.system(size: 15))
                    .foregroundStyle(muted)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.updatesFrequently)
                if !transcript.isEmpty {
                    Text("\u{201C}\(transcript)\u{201D}")
                        .font(.system(size: 14).italic())
                        .foregroundStyle(text)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 16)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity)
                        .background(surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                if state != .idle {
                    muteButton
                }
                if let activityText, !activityText.isEmpty {
                    Text(activityText)
                        .font(.system(size: 13))
                        .foregroundStyle(muted)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { animating = true }
    }

    private var callButton: some View {
        Button(action: onToggleCall) {
            Image(systemName: state == .idle ? "phone.fill" : "phone.down.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 100, height: 100)
                .background(fill, in: Circle())
                .background { pulseRing }
                .scaleEffect(state == .speaking && animating && !reduceMotion ? 1.05 : 1)
                .animation(
                    state == .speaking && !reduceMotion
                        ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true) : .default,
                    value: state == .speaking && animating)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings(state == .idle ? "Start voice conversation" : "End voice conversation"))
        .accessibilityValue(statusLabel)
    }

    @ViewBuilder private var pulseRing: some View {
        if pulses, !reduceMotion {
            Circle()
                .stroke(pulseColor.opacity(animating ? 0 : 0.4), lineWidth: animating ? 2 : 20)
                .scaleEffect(animating ? 1.4 : 1)
                .animation(
                    .easeOut(duration: state == .connecting ? 1.5 : 2).repeatForever(autoreverses: false),
                    value: animating)
                .accessibilityHidden(true)
        }
    }

    private var muteButton: some View {
        Button(action: onToggleMute) {
            Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isMuted ? Color.white : text)
                .frame(width: 48, height: 48)
                .background(isMuted ? Self.red : background, in: Circle())
                .overlay(Circle().stroke(isMuted ? Self.red : border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(strings(isMuted ? "Unmute" : "Mute"))
    }

    private var pulses: Bool { state == .connecting || state == .ready || state == .listening }

    private var fill: Color {
        switch state {
        case .idle, .speaking: return accent
        case .connecting: return surface
        case .ready, .listening: return Self.green
        case .processing: return Self.amber
        case .error: return Self.red
        }
    }

    private var iconColor: Color { state == .connecting ? accent : .white }
    private var pulseColor: Color { state == .connecting ? accent : Self.green }

    private static let green = Color(hexString: "#22C55E")
    private static let amber = Color(hexString: "#F59E0B")
    private static let red = Color(hexString: "#EF4444")
    private var accent: Color { Color(hexString: theme?.primaryColor ?? "#0066FF") }
    private var muted: Color { Color(hexString: theme?.mutedTextColor ?? "#64748B") }
    private var text: Color { Color(hexString: theme?.textColor ?? "#1E293B") }
    private var surface: Color { Color(hexString: theme?.surfaceColor ?? "#F1F5F9") }
    private var background: Color { Color(hexString: theme?.backgroundColor ?? "#FFFFFF") }
    private var border: Color { Color(hexString: theme?.borderColor ?? "#E2E8F0") }
}
