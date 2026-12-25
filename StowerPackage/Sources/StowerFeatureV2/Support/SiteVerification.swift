import Foundation
import WebKit

/// The site answered with a check that a person is asking, or turned Stower
/// away, instead of showing the article.
///
/// Nothing Stower does by itself can or should pass one. The user can, in a
/// page Stower shows them: see `SiteVerificationPage`.
struct SiteVerificationRequiredError: Error, LocalizedError, Equatable {
    var errorDescription: String? {
        "This site didn’t let Stower in. Open the page to show that you’re human and save the article."
    }
}

enum SiteCheck {
    /// Whether a response is a security check standing in for the page.
    ///
    /// Cloudflare says so in a header, which holds for every language and
    /// wording of the check. Text such as "Just a moment…" does not, and an
    /// article may quote it.
    static func isCheck(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return http.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
    }

    /// Whether the site turned the request away. Some do so with a plain
    /// page and no check on it; the same page may still open for the user.
    static func isRefusal(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return [401, 403, 429].contains(http.statusCode)
    }
}

/// The sites whose check the user has passed in Stower.
///
/// Every other page is captured in a private session that leaves nothing on
/// disk. These keep their cookies, in a store used for nothing else, so that
/// the next article from the same site need not ask again.
@MainActor
enum VerifiedSites {
    private static let hostsKey = "stower.verifiedSiteHosts"
    private static let storeID = UUID(uuidString: "7B0B6C5E-3E0C-4C55-9E0B-5B1B0F7C2A41")

    static var dataStore: WKWebsiteDataStore {
        storeID.map(WKWebsiteDataStore.init(forIdentifier:)) ?? .nonPersistent()
    }

    static func contains(_ url: URL, in defaults: UserDefaults = .standard) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return defaults.stringArray(forKey: hostsKey)?.contains(host) ?? false
    }

    static func insert(_ url: URL, in defaults: UserDefaults = .standard) {
        guard let host = url.host()?.lowercased(), !contains(url, in: defaults) else { return }
        defaults.set((defaults.stringArray(forKey: hostsKey) ?? []) + [host], forKey: hostsKey)
    }
}

/// A page the user sees and can use, so they can pass a site's check.
///
/// It reports the moment the site answers with the page itself. That page is
/// then captured where it is, in the same web view.
@MainActor
public final class SiteVerificationPage: NSObject {
    enum Event: Equatable {
        case passed
        /// The site refused the page. What it says is on screen.
        case refused
        case failed(String)
    }

    let url: URL
    let webView: WKWebView
    var onEvent: ((Event) -> Void)?

    /// How long to wait for the rest of a page once the site has let the
    /// user in. The capture waits for what matters by itself.
    private let settleTime: Duration
    private let remember: @MainActor (URL) -> Void
    private var isAllowedIn = false
    private var hasReported = false
    private var settling: Task<Void, Never>?

    init(
        url: URL,
        dataStore: WKWebsiteDataStore = VerifiedSites.dataStore,
        settleTime: Duration = .seconds(10),
        remember: @escaping @MainActor (URL) -> Void = { VerifiedSites.insert($0) }
    ) {
        self.url = url
        self.settleTime = settleTime
        self.remember = remember
        // The browser's own user agent: the site is being shown to a person
        // in a browser, and that is what it should be told.
        self.webView = WKWebView(
            frame: .zero,
            configuration: WebArticleCaptureSession.makeConfiguration(dataStore: dataStore)
        )
        super.init()
        webView.navigationDelegate = self
    }

    func load() {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        webView.load(request)
    }

    /// Takes the page off the screen and saves the article in it.
    func capture() async throws -> CapturedWebArticle {
        webView.removeFromSuperview()
        // The capture sizes the page itself, now that no container does.
        webView.translatesAutoresizingMaskIntoConstraints = true
        return try await WebArticleCaptureSession.capture(openIn: webView, sourceURL: url)
    }

    private func report(_ event: Event) {
        guard !hasReported else { return }
        hasReported = true
        settling?.cancel()
        if event == .passed {
            // Both ends of a redirect: the next link may name either.
            remember(url)
            if let finalURL = webView.url, finalURL.host() != url.host() { remember(finalURL) }
        }
        onEvent?(event)
    }
}

extension SiteVerificationPage: WKNavigationDelegate {
    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased(),
              ["http", "https", "about", "data", "blob"].contains(scheme)
        else { return .cancel }
        return .allow
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse {
            // An error page is left on screen for the user to read.
            isAllowedIn = (200..<300).contains(response.statusCode) && !SiteCheck.isCheck(response)
            if !hasReported, SiteCheck.isRefusal(response), !SiteCheck.isCheck(response) {
                onEvent?(.refused)
            }
        }
        return .allow
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation?) {
        settling?.cancel()
        guard isAllowedIn else { return }
        settling = Task { [weak self, settleTime] in
            try? await Task.sleep(for: settleTime)
            guard !Task.isCancelled else { return }
            self?.report(.passed)
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        if isAllowedIn { report(.passed) }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: Error) {
        reportFailure(error)
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation?,
        withError error: Error
    ) {
        reportFailure(error)
    }

    private func reportFailure(_ error: Error) {
        // A page that moves on by itself cancels the load it replaces.
        let error = error as NSError
        guard error.code != NSURLErrorCancelled, error.domain != "WebKitErrorDomain" else { return }
        report(.failed("The page couldn’t be loaded: \(error.localizedDescription)"))
    }
}
