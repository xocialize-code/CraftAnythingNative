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
    /// A project whose right panel should show the browser when it's on screen (a website original,
    /// a finished web build, a page a builder opened).
    var panelRequest: String?
    /// When a builder last put a page in front of the person (person_browser_show), so a finished
    /// build doesn't replace it with its front page.
    @ObservationIgnored var builderShowedAt: Date?
    /// Pick mode: a click on the page picks the element under it instead of using it.
    var picking = false
    /// What the person picked on this page, each with their comment (see BrowserPicks.swift).
    var picks: [BrowserPick] = []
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
        installPicking()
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

    /// Open `url` and wait (up to `timeout`) for it to load: nil when it did, else why not.
    func openAndWait(_ url: URL, timeout: Duration = .seconds(20)) async -> String? {
        open(url)
        let deadline = ContinuousClock.now + timeout
        try? await Task.sleep(for: .milliseconds(200))
        while loading && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if let error { return error }
        return loading ? "The page was still loading after \(timeout)." : nil
    }

    /// Show what a finished build made at `site`: the same page again when the browser is already on
    /// the build's site (reloaded, for the new build), else its front page.
    func present(_ site: URL) {
        if let here = url, here.scheme == site.scheme, here.host == site.host, here.port == site.port {
            web.reload()
        } else {
            open(site)
        }
    }

    /// Where the person is on the page: the viewport, how far they've scrolled, and what they've
    /// selected.
    func viewState() async -> [String: JSONValue] {
        let script = "JSON.stringify({w: innerWidth, h: innerHeight, x: scrollX, y: scrollY, ph: document.documentElement.scrollHeight, sel: String(getSelection() || '')})"
        guard let json = try? await web.evaluateJavaScript(script) as? String, let v = JSONValue.parse(json) else { return [:] }
        var state: [String: JSONValue] = [
            "viewport": ["width": v["w"] ?? .null, "height": v["h"] ?? .null],
            "scroll": ["x": v["x"] ?? .null, "y": v["y"] ?? .null, "page_height": v["ph"] ?? .null],
        ]
        if let sel = v["sel"]?.string, !sel.isEmpty { state["selected_text"] = .string(String(sel.prefix(4_000))) }
        return state
    }

    /// What the person sees, saved in `projectFolder` for its builder to read: a picture of the
    /// visible part of the page (`page.png`) and the page's text with its address and title
    /// (`page.txt`), in a folder of their own under `shared/`. The paths are relative to the
    /// project folder, where the builder works.
    func sharePage(into projectFolder: String) async -> Result<SharedPage, BuildStartError> {
        guard let url = web.url else { return .failure(BuildStartError(message: "No page is open.")) }
        let stamp = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.omitted).time(includingFractionalSeconds: false).timeSeparator(.omitted))
            .replacingOccurrences(of: "T", with: "-")
        let relative = "shared/page-\(stamp)"
        let dir = URL(fileURLWithPath: projectFolder).appendingPathComponent(relative)
        do {
            let image = try await web.takeSnapshot(configuration: nil)
            guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                return .failure(BuildStartError(message: "The page's picture couldn't be made."))
            }
            let body = (try? await web.evaluateJavaScript("document.body ? document.body.innerText : ''") as? String) ?? ""
            let text = "Address: \(url.absoluteString)\nTitle: \(title)\n\n" + String(body.prefix(100_000))
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent("page.png"))
            try Data(text.utf8).write(to: dir.appendingPathComponent("page.txt"))
        } catch {
            return .failure(BuildStartError(message: "The page couldn't be saved: \(error.localizedDescription)"))
        }
        var page = SharedPage(url: url, title: title, picture: "\(relative)/page.png", text: "\(relative)/page.txt")
        if !picks.isEmpty {
            page.picks = await savePicks(into: dir, relativeTo: URL(fileURLWithPath: projectFolder))
            page.picksFile = "\(relative)/picks.json"
        }
        return .success(page)
    }

    private func pageChanged(_ web: WKWebView) {
        // Picks belong to the page they were made on.
        if web.url != url {
            picks = []
            picking = false
        }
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
        VStack(spacing: 0) {
            BrowserBar()
            Divider()
            BrowserPage(empty: "Type an address above. Craft Anything can make a copy of the page you're on.")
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

/// A page shared with a builder: its address and title, and where its picture and text were saved,
/// relative to the project folder.
struct SharedPage {
    var url: URL
    var title: String
    var picture: String
    var text: String
    /// The parts of the page the person picked, as saved (see `BrowserModel.savePicks`).
    var picks: [JSONValue] = []
    var picksFile: String?

    /// What the builder is told, after the person's own words.
    func message(_ words: String) -> String {
        let said = words.isEmpty ? "Have a look at this page." : words
        let named = title.isEmpty ? url.absoluteString : "\(url.absoluteString) (\(title))"
        var message = "\(said)\n\nI'm sharing the page I'm looking at in Craft Anything's browser: \(named). What I see is pictured in \(picture), and the page's text is in \(text), in the project folder."
        if !picks.isEmpty, let picksFile {
            let lines = picks.map { p -> String in
                let n = p["number"]?.int ?? 0
                let what = p["selector"]?.string ?? ""
                let comment = p["comment"]?.string ?? ""
                let pic = p["picture"]?.string.map { ", pictured in \($0)" } ?? ""
                return "\(n). \(what)\(pic)\(comment.isEmpty ? "" : ": \(comment)")"
            }
            message += "\n\nI picked \(picks.count == 1 ? "this part" : "these parts") of the page (numbered on the page picture too; its styles, box and markup are in \(picksFile)):\n" + lines.joined(separator: "\n")
        }
        return message
    }
}

/// Back, forward, reload or stop, and the address; with `picks`, the switch for pick mode.
struct BrowserBar: View {
    @Environment(BrowserModel.self) private var browser
    var picks = false

    var body: some View {
        @Bindable var browser = browser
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
            if picks {
                Toggle(isOn: Binding(get: { browser.picking }, set: { browser.setPicking($0) })) {
                    Label("Pick", systemImage: "scope")
                }
                .toggleStyle(.button)
                .disabled(browser.url == nil)
                .help(browser.picking ? "Stop picking: clicks use the page again" : "Pick parts of the page to point the builder at: click one, then say what about it")
                .accessibilityIdentifier("browserPick")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(8)
    }
}

/// The page, what to do when none is open (`empty`), and why a page didn't load.
struct BrowserPage: View {
    @Environment(BrowserModel.self) private var browser
    let empty: String

    var body: some View {
        ZStack {
            WebViewHost(web: browser.web)
            if browser.url == nil {
                ContentUnavailableView {
                    Label("Open a website", systemImage: "globe")
                } description: {
                    Text(empty)
                }
                .background(.background)
            }
        }
        if let e = browser.error {
            Divider()
            Text(e).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(8).textSelection(.enabled)
                .accessibilityIdentifier("browserError")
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
