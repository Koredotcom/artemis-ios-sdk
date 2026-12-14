import SwiftUI

/// "Speaking…" and a Stop button, shown as the last item inside the reply being read aloud
/// (below its text or template), like the Web SDK's `.chat-speech-speaking-badge`.
struct ReadAloudSpeakingBadge: View {
    @Environment(\.chatStrings) private var strings
    let color: Color
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(strings("Speaking…"))
                .font(.system(size: 12))
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    // A 44 pt touch target without making the bubble taller.
                    .padding(12)
                    .contentShape(Rectangle())
                    .padding(-12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings("Stop reading"))
        }
        .foregroundStyle(color)
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
    }
}
