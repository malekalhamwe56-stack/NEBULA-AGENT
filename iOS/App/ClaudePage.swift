// Added in this copy of Mobile Dive (Apache 2.0). See NOTICE.
import SwiftUI
import UIKit

/// Claude with the owner's own API key.
struct ClaudePage: View {
    /// Says what was wrong with the key, or nothing once it is saved.
    let paste: (String) async -> String?
    let close: () -> Void
    var body: some View {
        FlightPage(title: "Claude", id: "claude.done", close: close) { ClaudeIntro() } bottom: { ClaudePaste(paste: paste) }
    }
}
struct ClaudeIntro: View {
    var body: some View {
        FlightTitle(title: "Claude, with your own key", words: "No ChatGPT plan needed. Experimental.")
        FlightSection {
            FlightRow(title: "Pay as you go", note: "About 7¢ a request with Sonnet. Anthropic bills it apart from any Claude plan.", icon: "creditcard")
            FlightRow(title: "What is shared", note: "Claude sees your screen and reads your words. Your voice stays on this iPhone.", icon: "eye")
            Link(destination: URL(string: "https://platform.claude.com/settings/keys")!) {
                FlightRow(title: "Get a key", note: "Create one in Claude Console and copy it. Your account needs credit.", icon: "key") { RowArrow(leaves: true) }
            }
            .buttonStyle(RowButton()).accessibilityIdentifier("claude.console")
        }
    }
}
struct ClaudePaste: View {
    let paste: (String) async -> String?
    @State private var trouble: String?
    @State private var checking = false
    var body: some View {
        VStack(spacing: 6) {
            if let trouble {
                Text(tr(trouble)).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.bottom, 4)
                    .accessibilityIdentifier("claude.trouble")
            }
            Button(checking ? "Checking…" : "Paste the key", action: add).buttonStyle(FlightButton()).disabled(checking)
                .accessibilityIdentifier("claude.paste")
        }
        .frame(maxWidth: 480).frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 10)
    }
    private func add() {
        guard let key = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), key.hasPrefix(ClaudeVault.start) else {
            trouble = "Copy a key from Claude Console first. It starts with sk-ant-."
            return
        }
        checking = true
        trouble = nil
        Task {
            trouble = await paste(key)
            checking = false
        }
    }
}
