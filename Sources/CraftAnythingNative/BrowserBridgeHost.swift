import CraftEngineKit
import Foundation

/// The windows' browsers, for builders: a builder's tool server asks (over `BrowserBridge`) what the
/// person is looking at, or to show them a page, and the answer comes from the browser of the window
/// showing that builder's project, else the one used last.
@MainActor
final class BrowserRegistry {
    static let shared = BrowserRegistry()

    private struct Entry {
        weak var browser: BrowserModel?
        var project: String?
        var touched: Date
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var server: BrowserBridgeServer?
    /// The app's engine, which serves a build's website for as long as the app runs (a builder's own
    /// preview stops with its turn).
    weak var engine: EngineModel?

    /// A window's browser, and the project it shows now (nil for another screen).
    func note(_ browser: BrowserModel, project: String?) {
        entries[ObjectIdentifier(browser)] = Entry(browser: browser, project: project, touched: .now)
    }

    func browser(for project: String?) -> BrowserModel? {
        entries = entries.filter { $0.value.browser != nil }
        let newest = { (a: Entry, b: Entry) in a.touched < b.touched }
        if let project, let e = entries.values.filter({ $0.project == project }).max(by: newest) { return e.browser }
        return entries.values.max(by: newest)?.browser
    }

    /// Listen at `path` for the builders' tool servers. A failure leaves builders without the tools'
    /// answers (they say the app can't be reached); the app works on.
    func listen(at path: String) {
        let server = BrowserBridgeServer(path: path) { request in await BrowserRegistry.answer(request) }
        do {
            try server.start()
            self.server = server
        } catch {
            NSLog("Craft Anything: the browser's socket at %@ couldn't be opened: %@", path, error.localizedDescription)
        }
    }

    func stop() { server?.stop() }

    static func answer(_ request: JSONValue) async -> JSONValue {
        let project = request["project"]?.string
        switch request["op"]?.string {
        case "page":
            return await shared.page(project: project, maxChars: request["max_chars"]?.int ?? 20_000, from: request["start_from_char"]?.int ?? 0)
        case "open": return await shared.open(request["url"]?.string ?? "", project: project)
        case "picks": return await shared.picks(project: project)
        default: return ["error": "Unknown request."]
        }
    }

    private func page(project: String?, maxChars: Int, from: Int) async -> JSONValue {
        guard let browser = browser(for: project), browser.url != nil else {
            // Not an error: nothing is shared yet, and the builder can ask.
            return ["open": false, "note": "No page is open in Craft Anything's browser. Ask the person to open it there (Browser, beside the build's conversation), or show one with person_browser_show."]
        }
        let folder = project ?? FileManager.default.temporaryDirectory.appendingPathComponent("CraftAnythingNative").path
        switch await browser.sharePage(into: folder) {
        case .failure(let e):
            return ["error": .string(e.message)]
        case .success(let page):
            let base = URL(fileURLWithPath: folder)
            let text = (try? String(contentsOf: base.appendingPathComponent(page.text), encoding: .utf8)) ?? ""
            let start = min(max(0, from), text.count)
            let part = String(text.dropFirst(start).prefix(max(0, maxChars)))
            var answer: [String: JSONValue] = [
                "open": true,
                "address": .string(page.url.absoluteString),
                "title": .string(page.title),
                "picture": .string(base.appendingPathComponent(page.picture).path),
                "text": .string(part),
                "text_file": .string(base.appendingPathComponent(page.text).path),
            ]
            if start + part.count < text.count { answer["next_start_from_char"] = .number(Double(start + part.count)) }
            answer.merge(await browser.viewState()) { a, _ in a }
            if !page.picks.isEmpty {
                answer["picks"] = .array(page.picks)
            }
            if project != nil {
                answer["picture_in_project"] = .string(page.picture)
                answer["text_file_in_project"] = .string(page.text)
            }
            return .object(answer)
        }
    }

    private func open(_ address: String, project: String?) async -> JSONValue {
        guard let url = await servedHere(address, project: project) ?? BrowserAddress.url(from: address) else {
            return ["error": "That isn't an http(s) address, or a path of this build's website."]
        }
        guard let browser = browser(for: project) else { return ["error": "Craft Anything has no window open to show it in."] }
        if let project { browser.panelRequest = project }
        browser.builderShowedAt = .now
        let failure = await browser.openAndWait(url)
        var answer: [String: JSONValue] = [
            "loaded": .bool(failure == nil),
            "address": .string(browser.url?.absoluteString ?? url.absoluteString),
            "title": .string(browser.title),
            "shown_beside_the_project": .bool(project != nil),
        ]
        if let failure { answer["error"] = .string(failure) }
        return .object(answer)
    }

    /// What the person picked on the page, with their comments, saved with a picture of each.
    private func picks(project: String?) async -> JSONValue {
        guard let browser = browser(for: project), browser.url != nil else {
            return ["picks": [], "note": "No page is open in Craft Anything's browser."]
        }
        guard !browser.picks.isEmpty else {
            return ["picks": [], "address": .string(browser.url?.absoluteString ?? ""), "note": "The person hasn't picked anything on this page. They can turn on Pick in the browser's bar and click the parts they mean."]
        }
        let folder = project.map { URL(fileURLWithPath: $0) }
        let stamp = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.omitted).time(includingFractionalSeconds: false).timeSeparator(.omitted))
            .replacingOccurrences(of: "T", with: "-")
        let dir = (folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("CraftAnythingNative")).appendingPathComponent("shared/picks-\(stamp)")
        let saved = await browser.savePicks(into: dir, relativeTo: folder)
        return ["address": .string(browser.url?.absoluteString ?? ""), "title": .string(browser.title), "picks": .array(saved)]
    }

    /// A page of the project's own website (a path such as `/about`, or an address on this
    /// computer), served by the app's engine at the same path, so it stays up after the builder's
    /// turn. Nil for anything else, or when the project has no website built.
    private func servedHere(_ address: String, project: String?) async -> URL? {
        guard let project, let engine else { return nil }
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        let path: String
        if trimmed.hasPrefix("/") {
            path = trimmed
        } else if let url = BrowserAddress.url(from: trimmed), let host = url.host, ["127.0.0.1", "localhost", "::1"].contains(host) {
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
            c?.scheme = nil
            c?.host = nil
            c?.port = nil
            path = c?.string ?? "/"
        } else {
            return nil
        }
        let r = await engine.call("project_preview", ["project": .string(project), "wait": false])
        guard let base = r.result?["url"]?.string, let root = URL(string: base) else { return nil }
        return URL(string: path, relativeTo: root)?.absoluteURL
    }
}
