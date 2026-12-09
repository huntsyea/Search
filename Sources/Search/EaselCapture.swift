import AppKit
import WebKit

/// The still and the live view use the same viewport. A clicked element also
/// carries a selector, so scrolling on the original tab is never required.
@MainActor
final class EaselCapture: NSView {
    weak var web: WKWebView?
    weak var browser: Browser?
    let source: URL
    let target: (board: UUID, object: UUID)?
    let profile: UUID
    private var start: CGPoint?
    private var area = CGRect.zero
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    static func begin(in browser: Browser, target: (UUID, UUID)? = nil) {
        guard let tab = browser.active, !tab.shy, let web = tab.built, let url = web.url,
            ["https", "http"].contains(url.scheme?.lowercased() ?? ""), web.window != nil
        else {
            NSSound.beep()
            return
        }
        web.subviews.compactMap { $0 as? EaselCapture }.forEach { $0.removeFromSuperview() }
        let picker = EaselCapture(web: web, browser: browser, source: url, target: target)
        web.addSubview(picker)
        web.window?.makeFirstResponder(picker)
    }
    init(web: WKWebView, browser: Browser, source: URL, target: (UUID, UUID)?) {
        self.web = web
        self.browser = browser
        self.source = source
        self.target = target
        profile = browser.profileID
        super.init(frame: web.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityLabel("Click an element or drag a capture region. Escape cancels.")
    }
    required init?(coder: NSCoder) { nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.16).setFill()
        let overlay = NSBezierPath(rect: bounds)
        if !area.isEmpty {
            overlay.appendRect(area)
            overlay.windingRule = .evenOdd
        }
        overlay.fill()
        NSColor.controlAccentColor.setStroke()
        NSBezierPath(rect: area).stroke()
        let tip = "Click an element or drag a region · Esc to cancel"
        let r = CGRect(x: 12, y: 12, width: 290, height: 28)
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        EaselDrawing.text(tip, in: r.insetBy(dx: 8, dy: 6), size: 12)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            removeFromSuperview()
            web?.window?.makeFirstResponder(web)
        } else {
            super.keyDown(with: event)
        }
    }
    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        area = bounds.intersection(
            CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)))
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let start, let web, let browser else {
            removeFromSuperview()
            return
        }
        let viewport = web.bounds.size
        let rect = area
        removeFromSuperview()
        Task { @MainActor in
            do {
                guard viewport.width > 0, viewport.height > 0, web.url == source else { return }
                let data =
                    try await web.callAsyncJavaScript(
                        """
                        const el = document.elementFromPoint(x * innerWidth, y * innerHeight);
                        const box = el?.getBoundingClientRect();
                        let node = el, path = [];
                        while (node && node.nodeType === 1) {
                            if (node.id) { path.unshift('#' + CSS.escape(node.id)); break; }
                            let n = 1, prev = node;
                            while ((prev = prev.previousElementSibling)) if (prev.localName === node.localName) n++;
                            path.unshift(CSS.escape(node.localName) + ':nth-of-type(' + n + ')');
                            node = node.parentElement;
                        }
                        return {w:innerWidth,h:innerHeight,x:box?.x||0,y:box?.y||0,
                            width:box?.width||0,height:box?.height||0,sx:scrollX,sy:scrollY,selector:path.join('>')};
                        """, arguments: ["x": start.x / viewport.width, "y": start.y / viewport.height], in: nil,
                        contentWorld: .defaultClient) as? [String: Any]
                guard let data, let w = data["w"] as? Double, let h = data["h"] as? Double, w > 0, h > 0 else { return }
                func number(_ key: String) -> Double { data[key] as? Double ?? 0 }
                let clicked = rect.width < 4 || rect.height < 4
                let css =
                    clicked
                    ? CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
                    : rect.applying(CGAffineTransform(scaleX: w / viewport.width, y: h / viewport.height))
                let region = css.intersection(CGRect(x: 0, y: 0, width: w, height: h))
                guard region.width >= 1, region.height >= 1, web.url == source else { return }
                let shot = WKSnapshotConfiguration()
                shot.rect = region.applying(CGAffineTransform(scaleX: viewport.width / w, y: viewport.height / h))
                let image = try await web.takeSnapshot(configuration: shot)
                guard web.url == source, browser.profileID == profile else { return }
                let clip = EaselClip(
                    url: source, viewport: CGSize(width: w, height: h), region: region,
                    scroll: CGPoint(x: number("sx"), y: number("sy")),
                    selector: clicked ? data["selector"] as? String : nil, space: browser.spaceID)
                try place(image, clip: clip, browser: browser)
            } catch { Easels.store(profile).problem = error.localizedDescription }
        }
    }
    private func place(_ image: NSImage, clip: EaselClip, browser: Browser) throws {
        let store = Easels.store(profile)
        let id: UUID
        if let target {
            id = target.board
        } else {
            let boards = store.boards
            let alert = NSAlert()
            alert.messageText = "Add Capture to Easel"
            let menu = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 280, height: 28))
            menu.addItem(withTitle: "New Easel")
            for board in boards { menu.menu?.addItem(NSMenuItem(title: board.title, action: nil, keyEquivalent: "")) }
            alert.accessoryView = menu
            alert.addButton(withTitle: "Add Capture")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if menu.indexOfSelectedItem == 0 {
                guard let new = store.make() else { return }
                id = new
            } else {
                id = boards[menu.indexOfSelectedItem - 1].id
            }
        }
        guard var doc = store.documents[id], !doc.removed else { return }
        let asset = try store.add(image)
        if let target {
            guard let i = doc.objects.firstIndex(where: { $0.id == target.object && !$0.removed }) else { return }
            doc.objects[i].asset = asset
            doc.objects[i].clip = clip
            doc.objects[i].modified = Date()
            doc.objects[i].frame.size.height = doc.objects[i].frame.width * clip.region.height / clip.region.width
        } else {
            let w = min(480, clip.region.width)
            var item = EaselObject(
                kind: .capture,
                frame: CGRect(
                    x: 80, y: max(140, (doc.visible.map { $0.frame.maxY }.max() ?? 0) + 20),
                    width: w, height: w * clip.region.height / clip.region.width))
            item.asset = asset
            item.clip = clip
            doc.objects.append(item)
        }
        if store.save(doc) { browser.show(InternalPage(.easels, id.uuidString)) }
    }
}

@MainActor
final class EaselPlayer: NSView, WKNavigationDelegate {
    let web: WKWebView
    let clip: EaselClip
    var failed: (() -> Void)?
    override var isFlipped: Bool { true }
    init(item: EaselObject, clip: EaselClip, browser: Browser) {
        self.clip = clip
        let space =
            clip.space.flatMap { wanted in browser.spaces.contains { $0.id == wanted } ? wanted : nil }
            ?? browser.spaceID
        web = WKWebView(
            frame: CGRect(origin: .zero, size: clip.viewport), configuration: Web.configuration(space: space))
        super.init(frame: item.frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(web)
        web.navigationDelegate = self
        web.load(URLRequest(url: clip.url))
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        bounds = CGRect(origin: .zero, size: clip.region.size)
        web.frame = CGRect(origin: CGPoint(x: -clip.region.minX, y: -clip.region.minY), size: clip.viewport)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            let ok = try? await web.callAsyncJavaScript(
                """
                if (selector) {
                    const el = document.querySelector(selector);
                    if (!el) return false;
                    const r = el.getBoundingClientRect();
                    window.scrollTo(scrollX+r.x-x,scrollY+r.y-y);
                } else { window.scrollTo(sx,sy); }
                return true;
                """,
                arguments: [
                    "selector": clip.selector ?? "", "x": clip.region.minX, "y": clip.region.minY,
                    "sx": clip.scroll.x, "sy": clip.scroll.y,
                ], in: nil, contentWorld: .defaultClient)
            if ok as? Bool != true { failed?() }
        }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed?() }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed?() }
    }
    func stop() {
        failed = nil
        web.navigationDelegate = nil
        web.stopLoading()
        web.removeFromSuperview()
        removeFromSuperview()
    }
}

extension EaselCanvas {
    func play(_ item: EaselObject) {
        guard let browser else { return }
        if players[item.id] != nil {
            pause(item.id)
            return
        }
        let clip: EaselClip
        if let saved = item.clip {
            clip = saved
        } else if let url = Self.video(item.text) {
            clip = EaselClip(
                url: url, viewport: CGSize(width: 480, height: 270),
                region: CGRect(x: 0, y: 0, width: 480, height: 270), scroll: .zero)
        } else {
            return
        }
        guard clip.canPlay else { return }
        let player = EaselPlayer(item: item, clip: clip, browser: browser)
        player.failed = { [weak self, weak player] in
            guard let self, self.players[item.id] === player else { return }
            self.pause(item.id)
            self.store.problem = "Live view unavailable. Open the source or recapture the region."
        }
        players[item.id] = player
        controls.playing.insert(item.id)
        addSubview(player)
    }
    static func video(_ string: String) -> URL? {
        guard let url = URL(string: string), let host = url.host()?.lowercased() else { return nil }
        let id: String?
        switch host {
        case "youtube.com", "www.youtube.com", "m.youtube.com":
            id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
        case "youtu.be": id = url.lastPathComponent
        case "vimeo.com", "www.vimeo.com":
            guard let number = UInt64(url.lastPathComponent) else { return nil }
            return URL(string: "https://player.vimeo.com/video/\(number)")
        default: return nil
        }
        guard let id, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://www.youtube-nocookie.com/embed/\(id)")
    }
}
