import SwiftUI

/// Shown under the assistant reply being read aloud: "Speaking…" and a Stop button.
struct ReadAloudSpeakingBadge: View {
    @Environment(\.chatStrings) private var strings
    let theme: ChatTheme?
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text(strings("Speaking…"))
                .font(.system(size: 12, weight: .medium))
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(accent.opacity(0.14), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings("Stop reading"))
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 16 * (theme?.spacingScale ?? 1))
        .accessibilityElement(children: .contain)
    }

    private var accent: Color { Color(hexString: theme?.primaryColor ?? "#0066FF") }
}
