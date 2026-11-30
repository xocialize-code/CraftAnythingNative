import AppKit
import CraftEngineKit
import SwiftUI
import WebKit

/// The window's browser: one web view, kept while the person moves around the sidebar, for looking
/// at websites, cloning one, and seeing a website a build made.
///
/// Its data store is private and forgotten when the window closes, and its pages are drawn light,
/// like the engine's own browser, which studies a site signed out and in light appearance: what's
/// shown here is close to what a clone starts from.
@MainActor @Observable
final class BrowserModel: NSObject, WKNavigationDelegate, WKUIDelegate {
    @ObservationIgnored let web: WKWebView
    /// What the address field shows: the page's address, or what's being typed.
    var address = ""
    var url: URL?
    var title = ""
    var loading = false
    var canGoBack = false
    var canGoForward = false
    var error: String?
    /// Counts the times something asked for the browser to be shown (a website preview), so the
    /// window switches to it.
    var showRequests = 0
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.appearance = NSAppearance(named: .aqua)
        observations = [
            web.observe(\.url) { [weak self] web, _ in MainActor.assumeIsolated { self?.pageChanged(web) } },
            web.observe(\.title) { [weak self] web, _ in MainActor.assumeIsolated { self?.title = web.title ?? "" } },
            web.observe(\.isLoading) { [weak self] web, _ in MainActor.assumeIsolated { self?.loading = web.isLoading } },
            web.observe(\.canGoBack) { [weak self] web, _ in MainActor.assumeIsolated { self?.canGoBack = web.canGoBack } },
            web.observe(\.canGoForward) { [weak self] web, _ in MainActor.assumeIsolated { self?.canGoForward = web.canGoForward } },
        ]
    }

    /// Open what's in the address field; false when it isn't an address.
    @discardableResult
    func go() -> Bool {
        guard let url = BrowserAddress.url(from: address) else {
            error = "That isn't a website's address."
            return false
        }
        open(url)
        return true
    }

    func open(_ url: URL) {
        error = nil
        address = url.absoluteString
        web.load(URLRequest(url: url))
    }

    /// Open `url` and bring the browser forward in its window.
    func show(_ url: URL) {
        open(url)
        showRequests += 1
    }

    private func pageChanged(_ web: WKWebView) {
        url = web.url
        if let u = web.url { address = u.absoluteString }
    }

    // A link that opens a new window opens here instead: the browser has one page.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { error = nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

    private func failed(_ e: Error) {
        let ns = e as NSError
        // A load replaced by another (a new address, a link clicked mid-load) isn't a failure.
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }  // frame load interrupted
        error = ns.localizedDescription
    }
}

/// Look at a website, and start a build that clones it.
struct BrowserView: View {
    @Environment(BrowserModel.self) private var browser
    @Environment(EngineModel.self) private var engine
    @Binding var selection: SidebarItem?
    @State private var prompt = ""
    @State private var starting = false
    @State private var startError: String?

    var body: some View {
        @Bindable var browser = browser
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button("Back", systemImage: "chevron.left") { browser.web.goBack() }
                    .disabled(!browser.canGoBack)
                    .accessibilityIdentifier("browserBack")
                Button("Forward", systemImage: "chevron.right") { browser.web.goForward() }
                    .disabled(!browser.canGoForward)
                    .accessibilityIdentifier("browserForward")
                if browser.loading {
                    Button("Stop", systemImage: "xmark") { browser.web.stopLoading() }.accessibilityIdentifier("browserStop")
                } else {
                    Button("Reload", systemImage: "arrow.clockwise") { browser.web.reload() }
                        .disabled(browser.url == nil)
                        .accessibilityIdentifier("browserReload")
                }
                TextField("Address", text: $browser.address, prompt: Text("example.com"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { browser.go() }
                    .accessibilityLabel("Address")
                    .accessibilityIdentifier("browserAddress")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(8)
            Divider()
            ZStack {
                WebViewHost(web: browser.web)
                if browser.url == nil {
                    ContentUnavailableView {
                        Label("Open a website", systemImage: "globe")
                    } description: {
                        Text("Type an address above. Craft Anything can make a copy of the page you're on, and a website a build made opens here when you press Play.")
                    }
                    .background(.background)
                }
            }
            if let e = browser.error {
                Divider()
                Text(e).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(8).textSelection(.enabled)
                    .accessibilityIdentifier("browserError")
            }
            Divider()
            cloneBar
        }
        .navigationTitle(browser.title.isEmpty ? "Browser" : browser.title)
    }

    private var cloneBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("What should the copy be?", text: $prompt, prompt: Text("A copy of this page (in Vue with JavaScript, say)"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(clone)
                    .accessibilityLabel("What should the copy be?")
                    .accessibilityIdentifier("clonePrompt")
                if starting { ProgressView().controlSize(.small) }
                Button("Clone This Site", action: clone)
                    .disabled(!canClone)
                    .accessibilityIdentifier("cloneSite")
            }
            Text(startError ?? footnote)
                .font(.caption)
                .foregroundStyle(startError == nil ? .secondary : Color.red)
                .textSelection(.enabled)
                .accessibilityIdentifier("cloneNote")
        }
        .padding(8)
    }

    private var footnote: String {
        if starting { return engine.waiting.isEmpty ? "Starting…" : "Waiting for your approval…" }
        if browser.url != nil && !BrowserAddress.canClone(browser.url) { return "Only a website on the web can be cloned." }
        return "Craft Anything studies the page in its own private browser, signed out: a sign-in made here doesn't carry over."
    }

    private var canClone: Bool { !starting && BrowserAddress.canClone(browser.url) }

    private func clone() {
        guard canClone, let url = browser.url else { return }
        let words = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        starting = true
        startError = nil
        Task {
            // The page the person is on, after redirects, not what they typed.
            let r = await engine.startBuild(request: words.isEmpty ? "A copy of this website." : words, target: url.absoluteString)
            starting = false
            switch r {
            case .success(let folder):
                prompt = ""
                selection = .project(folder)
            case .failure(let e):
                startError = e.message
            }
        }
    }
}

/// Puts the browser's web view in the window. The view outlives this host: moving away and back
/// shows the same page.
private struct WebViewHost: NSViewRepresentable {
    let web: WKWebView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        web.removeFromSuperview()
        web.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
