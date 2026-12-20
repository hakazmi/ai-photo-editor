import SafariServices
import SwiftUI

/// Terms / Privacy and other web pages, in-app (SFSafariViewController).
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// A URL to show in `SafariView` (sheet item).
struct WebPage: Identifiable, Equatable {
    let url: URL
    var id: String { url.absoluteString }

    static let terms = WebPage(url: AppConfig.termsURL)
    static let privacy = WebPage(url: AppConfig.privacyURL)
    static let support = WebPage(url: AppConfig.supportURL)
}

extension View {
    /// Presents `page` in Safari View Controller.
    func safariSheet(_ page: Binding<WebPage?>) -> some View {
        sheet(item: page) { page in
            SafariView(url: page.url).ignoresSafeArea()
        }
    }
}
