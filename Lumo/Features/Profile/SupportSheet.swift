import SwiftUI
import UIKit

/// Profile → Help & support: the support page (in-app Safari) or "Email us" (Mail with the app and iOS version).
/// Without a mail app the address is copied instead.
struct SupportSheet: View {
    let onClose: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var page: WebPage?
    @State private var toast: ToastMessage?

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "questionmark.bubble")
                .padding(.bottom, 6)
            Text("Help & support")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("support.title")
            Text("Find answers to common questions, or email us. We reply within 2 business days.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            PrimaryButton(title: "Open support page") { page = .support }
                .accessibilityIdentifier("support.page")
            GlassButton(title: "Email us", systemImage: "envelope") { email() }
                .accessibilityIdentifier("support.email")
                .accessibilityHint("Opens Mail with \(AppConfig.supportEmail)")
            Button("Cancel", action: onClose)
                .font(LumoTextStyle.headline.font)
                .foregroundStyle(LumoColor.textSecondary)
                .frame(minHeight: LumoMetrics.minTapTarget)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .accessibilityIdentifier("support.cancel")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 34)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoToast($toast, duration: 3)
        .lumoSheet(height: 430)
        .safariSheet($page)
        .task {   // DEBUG `-supportPage`: open the page once the sheet is up (a sheet can't present while it animates in)
            guard DebugLaunch.flag("supportPage") else { return }
            try? await Task.sleep(for: .milliseconds(700))
            page = .support
        }
    }

    private func email() {
        guard let url = AppConfig.supportMailURL else { return }
        openURL(url) { accepted in
            guard !accepted else { return }
            UIPasteboard.general.string = AppConfig.supportEmail
            toast = ToastMessage(text: "No mail app. Address copied: \(AppConfig.supportEmail)", systemImage: "doc.on.doc")
        }
    }
}

#if DEBUG
#Preview {
    Color.clear.sheet(isPresented: .constant(true)) { SupportSheet(onClose: {}) }
}
#endif
