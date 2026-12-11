import SwiftUI
#if canImport(SafariServices) && os(iOS)
import SafariServices
#endif

/// A URL to show in the in-app browser. Identifiable for `.sheet(item:)`.
struct BrowserPage: Identifiable, Equatable {
    let url: URL
    var id: String { url.absoluteString }
}

extension View {
    /// Shows `page` in Safari inside the app (iOS), so the user returns to the
    /// same onboarding step by closing it. On the Mac it opens the browser.
    func browserSheet(_ page: Binding<BrowserPage?>) -> some View {
        modifier(BrowserSheet(page: page))
    }
}

private struct BrowserSheet: ViewModifier {
    @Binding var page: BrowserPage?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        #if os(iOS)
        content.sheet(item: $page) { page in
            SafariView(url: page.url).ignoresSafeArea()
        }
        #else
        content.onChange(of: page) { _, next in
            guard let next else { return }
            openURL(next.url)
            page = nil
        }
        #endif
    }
}

#if os(iOS)
private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif
