import AppKit
import CraftEngineKit
import WebKit

/// An element the person picked on the page, to point a builder at it: what it is, where it sits,
/// how it's styled, and what they said about it.
struct BrowserPick: Identifiable, Equatable {
    let id: Int
    var selector: String
    var tag: String
    var text: String
    var html: String
    /// Where it sat in the page (CSS pixels from the page's top left) when it was picked.
    var box: CGRect
    var styles: [String: String]
    var comment = ""

    /// A line naming it: its tag and selector, and the start of its text.
    var label: String {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? selector : "\(selector) “\(words.prefix(40))\(words.count > 40 ? "…" : "")”"
    }
}

extension BrowserModel {
    /// The world the picking script runs in, apart from the page's own scripts.
    static let pickWorld = WKContentWorld.world(name: "craft-anything-pick")

    func installPicking() {
        let controller = web.configuration.userContentController
        controller.addUserScript(WKUserScript(source: Self.pickScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.pickWorld))
        controller.add(PickMessages(self), contentWorld: Self.pickWorld, name: "craftAnythingPick")
    }

    /// Turn pick mode on or off on the page.
    func setPicking(_ on: Bool) {
        picking = on
        web.evaluateJavaScript(on ? "window.__caPick && __caPick.start()" : "window.__caPick && __caPick.stop()", in: nil, in: Self.pickWorld) { _ in }
    }

    func removePick(_ id: Int) {
        picks.removeAll { $0.id == id }
        web.evaluateJavaScript("window.__caPick && __caPick.unmark(\(id))", in: nil, in: Self.pickWorld) { _ in }
    }

    func clearPicks() {
        picks = []
        web.evaluateJavaScript("window.__caPick && __caPick.clear()", in: nil, in: Self.pickWorld) { _ in }
    }

    /// A pick the page sent.
    func received(_ body: Any) {
        guard let d = body as? [String: Any] else { return }
        let box = d["box"] as? [String: Double] ?? [:]
        let id = (picks.map(\.id).max() ?? 0) + 1
        picks.append(BrowserPick(
            id: id,
            selector: d["selector"] as? String ?? "",
            tag: d["tag"] as? String ?? "",
            text: d["text"] as? String ?? "",
            html: d["html"] as? String ?? "",
            box: CGRect(x: box["x"] ?? 0, y: box["y"] ?? 0, width: box["w"] ?? 0, height: box["h"] ?? 0),
            styles: d["styles"] as? [String: String] ?? [:]))
        web.evaluateJavaScript("window.__caPick && __caPick.number(\(id))", in: nil, in: Self.pickWorld) { _ in }
    }

    /// Save the picks for a builder in `dir`: a picture of each one as it shows now (when it's on
    /// screen), and `picks.json` with everything about them. What's returned is for the builder's
    /// tool: the picks, with their pictures' paths relative to `projectFolder` when given.
    func savePicks(into dir: URL, relativeTo projectFolder: URL?) async -> [JSONValue] {
        var saved: [JSONValue] = []
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for pick in picks {
            var entry: [String: JSONValue] = [
                "number": .number(Double(pick.id)),
                "comment": .string(pick.comment),
                "selector": .string(pick.selector),
                "tag": .string(pick.tag),
                "text": .string(String(pick.text.prefix(500))),
                "html": .string(pick.html),
                "box": ["x": .number(pick.box.minX), "y": .number(pick.box.minY), "width": .number(pick.box.width), "height": .number(pick.box.height)],
                "styles": .object(pick.styles.mapValues { .string($0) }),
            ]
            if let picture = await picture(of: pick) {
                let file = dir.appendingPathComponent("pick-\(pick.id).png")
                if (try? picture.write(to: file)) != nil {
                    entry["picture"] = .string(relative(file, to: projectFolder))
                }
            } else {
                entry["picture_note"] = "It wasn't on screen when the page was sent, so it has no picture."
            }
            saved.append(.object(entry))
        }
        if let data = JSONValue.array(saved).compact().data(using: .utf8) {
            try? data.write(to: dir.appendingPathComponent("picks.json"))
        }
        return saved
    }

    private func relative(_ file: URL, to folder: URL?) -> String {
        guard let folder, file.path.hasPrefix(folder.path + "/") else { return file.path }
        return String(file.path.dropFirst(folder.path.count + 1))
    }

    /// A PNG of the part of the screen the pick covers now, a little padded; nil when it's off screen.
    private func picture(of pick: BrowserPick) async -> Data? {
        let find = "(() => { const e = document.querySelector(\(Self.jsString(pick.selector))); if (!e) return null; const r = e.getBoundingClientRect(); return JSON.stringify({x: r.left, y: r.top, w: r.width, h: r.height, vw: innerWidth, vh: innerHeight}); })()"
        guard let json = try? await web.evaluateJavaScript(find, in: nil, contentWorld: Self.pickWorld) as? String,
              let r = JSONValue.parse(json), let x = r["x"]?.number, let y = r["y"]?.number, let w = r["w"]?.number, let h = r["h"]?.number,
              let vw = r["vw"]?.number, let vh = r["vh"]?.number
        else { return nil }
        let visible = CGRect(x: x - 8, y: y - 8, width: w + 16, height: h + 16).intersection(CGRect(x: 0, y: 0, width: vw, height: vh))
        guard !visible.isNull, visible.width >= 2, visible.height >= 2 else { return nil }
        let config = WKSnapshotConfiguration()
        config.rect = visible
        guard let image = try? await web.takeSnapshot(configuration: config), let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    static func jsString(_ s: String) -> String {
        (try? String(data: JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// Runs in its own world: pick mode outlines what's under the pointer and turns a click into a
    /// pick (the page never sees it); each pick keeps a numbered badge. Its marks live in a shadow
    /// root, so the page's styles don't reach them.
    static let pickScript = #"""
        (() => {
          if (window.__caPick) return;
          const host = document.createElement('div');
          host.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none';
          const root = host.attachShadow({mode: 'closed'});
          const hover = document.createElement('div');
          hover.style.cssText = 'position:absolute;box-sizing:border-box;display:none;border:2px solid #0a84ff;background:rgba(10,132,255,.12);border-radius:3px;pointer-events:none';
          root.appendChild(hover);
          const marks = new Map();
          let on = false;
          const attach = () => { if (!host.isConnected) document.documentElement.appendChild(host); };
          // Clamped to the page's width, so a mark never makes the page scroll sideways.
          const place = (el, r) => {
            const maxW = document.documentElement.clientWidth;
            const left = Math.max(0, r.left), right = Math.min(maxW, r.right);
            el.style.left = (left + scrollX) + 'px'; el.style.top = (r.top + scrollY) + 'px';
            el.style.width = Math.max(0, right - left) + 'px'; el.style.height = r.height + 'px';
          };
          const selector = (e) => {
            if (e.id && document.querySelectorAll('#' + CSS.escape(e.id)).length === 1) return '#' + CSS.escape(e.id);
            const parts = [];
            for (let n = e; n && n.nodeType === 1 && n !== document.documentElement; n = n.parentElement) {
              if (n.id && document.querySelectorAll('#' + CSS.escape(n.id)).length === 1) { parts.unshift('#' + CSS.escape(n.id)); break; }
              let part = n.localName;
              const same = n.parentElement ? [...n.parentElement.children].filter(c => c.localName === n.localName) : [];
              if (same.length > 1) part += ':nth-of-type(' + (same.indexOf(n) + 1) + ')';
              parts.unshift(part);
              if (parts.length >= 6) break;
            }
            return parts.join(' > ');
          };
          const keys = ['color','background-color','background-image','font-family','font-size','font-weight','line-height','text-align','padding','margin','border','border-radius','box-shadow','display','width','height','gap'];
          // The page as a whole isn't a part of it.
          const pickable = (e) => e instanceof Element && e !== document.documentElement && e !== document.body;
          const move = (ev) => {
            if (!on) return;
            const e = ev.target;
            if (!pickable(e)) { hover.style.display = 'none'; return; }
            attach();
            place(hover, e.getBoundingClientRect());
            hover.style.display = 'block';
          };
          const click = (ev) => {
            if (!on) return;
            ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation();
            const e = ev.target;
            if (!pickable(e)) return;
            const r = e.getBoundingClientRect();
            const cs = getComputedStyle(e);
            const styles = {};
            for (const k of keys) { const v = cs.getPropertyValue(k); if (v && v !== 'none' && v !== 'normal') styles[k] = v; }
            let html = e.outerHTML || '';
            if (html.length > 2000) html = html.slice(0, 2000) + '…';
            const sel = selector(e);
            pending.push({el: e, sel});
            window.webkit.messageHandlers.craftAnythingPick.postMessage({
              selector: sel, tag: e.localName, text: (e.innerText || e.textContent || '').trim().slice(0, 500), html,
              box: {x: r.left + scrollX, y: r.top + scrollY, w: r.width, h: r.height}, styles
            });
          };
          const pending = [];
          const swallow = (ev) => { if (on) { ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation(); } };
          addEventListener('mousemove', move, true);
          addEventListener('click', click, true);
          for (const t of ['mousedown','mouseup','pointerdown','pointerup','auxclick','dblclick','submit']) addEventListener(t, swallow, true);
          window.__caPick = {
            start() { on = true; attach(); document.documentElement.style.cursor = 'crosshair'; },
            stop() { on = false; hover.style.display = 'none'; document.documentElement.style.cursor = ''; },
            number(id) {
              const p = pending.shift(); if (!p) return;
              const box = document.createElement('div');
              box.style.cssText = 'position:absolute;box-sizing:border-box;border:2px solid #ff9f0a;border-radius:3px;pointer-events:none';
              const badge = document.createElement('div');
              badge.textContent = String(id);
              badge.style.cssText = 'position:absolute;left:-2px;top:-20px;min-width:18px;height:18px;padding:0 4px;border-radius:9px;background:#ff9f0a;color:#000;font:600 12px -apple-system,system-ui,sans-serif;line-height:18px;text-align:center';
              box.appendChild(badge);
              place(box, p.el.getBoundingClientRect());
              root.appendChild(box);
              marks.set(id, box);
            },
            unmark(id) { const m = marks.get(id); if (m) { m.remove(); marks.delete(id); } },
            clear() { for (const m of marks.values()) m.remove(); marks.clear(); pending.length = 0; }
          };
        })();
        """#
}

/// Hands the page's messages to the browser without the web view keeping the browser alive.
private final class PickMessages: NSObject, WKScriptMessageHandler {
    weak var browser: BrowserModel?
    init(_ browser: BrowserModel) { self.browser = browser }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        MainActor.assumeIsolated { browser?.received(body) }
    }
}
