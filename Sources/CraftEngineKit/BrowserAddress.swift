import Foundation

/// What the app's browser makes of an address typed into it, and which pages it can clone.
public enum BrowserAddress {
    /// The page a typed address opens: an http(s) address as it is, one without a scheme over https
    /// (http for this computer's own servers, `localhost` and `127.0.0.1`, which serve previews).
    /// Nil for anything that isn't an address: the browser doesn't search.
    public static func url(from typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return url.host?.isEmpty == false ? url : nil
        }
        // "example.com:8080" parses with "example.com" as its scheme: anything with "://" that
        // isn't http(s) is refused, the rest is a host.
        guard !text.contains("://") else { return nil }
        let host = text.split(whereSeparator: { $0 == "/" || $0 == ":" || $0 == "?" || $0 == "#" }).first.map(String.init) ?? ""
        let local = host == "localhost" || host == "127.0.0.1" || host == "[::1]"
        guard local || (host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".")) else { return nil }
        guard let url = URL(string: (local ? "http://" : "https://") + text), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// A page the engine can study for a clone: a website on the web, not a file, an internal page
    /// or this computer's own previews.
    public static func canClone(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty
        else { return false }
        return !["localhost", "127.0.0.1", "::1"].contains(host)
    }
}
