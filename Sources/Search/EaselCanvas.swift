import AppKit
import SwiftUI
import WebKit

enum EaselTool: String, CaseIterable {
    case pointer, image, text, ellipse, rectangle, arrow, pen
    var icon: String {
        switch self {
        case .pointer: "cursorarrow"
        case .image: "photo"
        case .text: "textformat"
        case .ellipse: "circle"
        case .rectangle: "rectangle"
        case .arrow: "arrow.up.right"
        case .pen: "scribble"
        }
    }
}

@MainActor
final class EaselControls: ObservableObject {
    @Published var tool = EaselTool.pointer
    @Published var selection: UUID?
    @Published var selectionFrame: CGRect?
    @Published var playing: Set<UUID> = []
    @Published var color = "blue"
    weak var canvas: EaselCanvas?
}

@MainActor
enum EaselDrawing {
    static let colors = ["ink", "blue", "teal", "green", "orange", "pink", "purple"]
    static func color(_ name: String) -> NSColor {
        switch name {
        case "blue": .systemBlue
        case "teal": .systemTeal
        case "green": .systemGreen
        case "orange": .systemOrange
        case "pink": .systemPink
        case "purple": .systemPurple
        default: .labelColor
        }
    }
    static let width: CGFloat = 960
    static func height(_ doc: EaselDocument) -> CGFloat {
        max(680, max(doc.titleObject.frame.maxY, doc.visible.map { $0.frame.maxY }.max() ?? 0) + 100)
    }

    static func text(
        _ string: String, in rect: CGRect, size: CGFloat, bold: Bool = false,
        italic: Bool = false, color: NSColor = .labelColor, centered: Bool = false
    ) {
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        let paragraph = NSMutableParagraphStyle()
        if centered { paragraph.alignment = .center }
        (string as NSString).draw(
            with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: italic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font,
                .foregroundColor: color, .paragraphStyle: paragraph,
            ])
    }

    static func attributed(_ item: EaselObject) -> NSMutableAttributedString {
        let font = NSFont.systemFont(ofSize: item.fontSize, weight: item.bold ? .bold : .regular)
        let design: NSFontDescriptor.SystemDesign =
            switch item.family {
            case "Serif": .serif
            case "Mono": .monospaced
            case "Rounded": .rounded
            default: .default
            }
        let styled =
            font.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: item.fontSize) } ?? font
        let content: NSMutableAttributedString
        if let data = item.richText, let rich = NSAttributedString(rtf: data, documentAttributes: nil),
            rich.string == item.text
        {
            content = NSMutableAttributedString(attributedString: rich)
        } else {
            content = NSMutableAttributedString(
                string: item.text,
                attributes: [
                    .font: item.italic ? NSFontManager.shared.convert(styled, toHaveTrait: .italicFontMask) : styled
                ])
        }
        content.addAttribute(
            .foregroundColor, value: color(item.color), range: NSRange(location: 0, length: content.length))
        return content
    }

    static func drawTitle(_ doc: EaselDocument) {
        let item = doc.titleObject
        guard !item.removed else { return }
        let value = attributed(item)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        value.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))
        value.draw(with: item.frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    static func draw(_ item: EaselObject, store: Easels) {
        let r = item.frame
        let ink = color(item.color)
        ink.setStroke()
        switch item.kind {
        case .rectangle, .ellipse:
            let path = item.kind == .ellipse ? NSBezierPath(ovalIn: r) : NSBezierPath(rect: r)
            ink.withAlphaComponent(0.14).setFill()
            path.fill()
            path.lineWidth = 3
            path.stroke()
        case .text:
            attributed(item).draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading])
        case .link:
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
            text(URL(string: item.text)?.host() ?? "Link", in: r.insetBy(dx: 9, dy: 7), size: 15, bold: true)
            text(
                item.text,
                in: CGRect(x: r.minX + 9, y: r.minY + 32, width: max(1, r.width - 18), height: max(1, r.height - 35)),
                size: 12, color: .linkColor)
        case .image, .capture:
            if let image = store.image(item.asset) {
                image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(rect: r).fill()
                text("Image unavailable", in: r.insetBy(dx: 6, dy: 6), size: 13)
            }
        case .arrow, .pen:
            let points = item.points.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) }
            guard let first = points.first, let last = points.last else { return }
            let path = NSBezierPath()
            path.lineWidth = 3
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: first)
            for point in points.dropFirst() { path.line(to: point) }
            if item.kind == .arrow {
                let angle = atan2(last.y - first.y, last.x - first.x)
                for offset in [-0.55, 0.55] {
                    path.move(to: last)
                    path.line(to: CGPoint(x: last.x - 13 * cos(angle + offset), y: last.y - 13 * sin(angle + offset)))
                }
            }
            path.stroke()
        }
    }

    static func image(_ doc: EaselDocument, store: Easels, scale: CGFloat = 1) -> NSImage? {
        let h = height(doc)
        guard h.isFinite, h > 0 else { return nil }
        // Bound the bitmap, while keeping every object in the exported image.
        let s = min(scale, 16000 / h, sqrt(32_000_000 / (width * h)))
        let w = max(1, Int(ceil(width * s)))
        let pixels = max(1, Int(ceil(h * s)))
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let ctx = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        let flipped = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
        NSGraphicsContext.current = flipped
        ctx.cgContext.translateBy(x: 0, y: CGFloat(pixels))
        ctx.cgContext.scaleBy(x: s, y: -s)
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(rect: CGRect(x: 0, y: 0, width: width, height: h)).fill()
        drawTitle(doc)
        for item in doc.visible { draw(item, store: store) }
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: CGSize(width: w, height: pixels))
        image.addRepresentation(rep)
        return image
    }
}

@MainActor
final class EaselCanvas: NSView, NSTextViewDelegate {
    let store: Easels
    let boardID: UUID
    let controls: EaselControls
    weak var browser: Browser?
    private var start = CGPoint.zero
    private var original: EaselObject?
    private var draft: EaselObject?
    private var resizing: (left: Bool, top: Bool)?
    private var path: [CGPoint] = []
    private let stroke = NSBezierPath()
    private var guides: [CGRect] = []
    private let history = UndoManager()
    private var editor: NSTextView?
    private var textID: UUID?
    private var initialTextObject: EaselObject?
    private var editedText = false
    var players: [UUID: EaselPlayer] = [:]
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var undoManager: UndoManager? { history }
    var doc: EaselDocument? { store.documents[boardID] }
    var selected: EaselObject? {
        if controls.selection == boardID, let heading = doc?.titleObject, !heading.removed { return heading }
        return doc?.objects.first { $0.id == controls.selection && !$0.removed }
    }

    init(store: Easels, id: UUID, controls: EaselControls, browser: Browser) {
        self.store = store
        boardID = id
        self.controls = controls
        self.browser = browser
        super.init(frame: CGRect(x: 0, y: 0, width: EaselDrawing.width, height: 1000))
        registerForDraggedTypes([Self.objectType, .fileURL, .URL, .png, .tiff, .string])
        history.levelsOfUndo = 80
        setAccessibilityElement(true)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel("Easel canvas")
    }
    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            finishText()
            stopPlayers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func update() {
        guard let doc else { return }
        let h = max(EaselDrawing.height(doc) + 420, enclosingScrollView?.contentView.bounds.height ?? 0)
        if frame.height != h { setFrameSize(CGSize(width: EaselDrawing.width, height: h)) }
        for (id, player) in players {
            if let item = doc.objects.first(where: { $0.id == id && !$0.removed }) {
                player.frame = item.frame
            } else {
                pause(id)
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let doc else { return }
        if draft?.id != boardID && (editor == nil || textID != boardID) { EaselDrawing.drawTitle(doc) }
        for item in doc.visible where item.id != draft?.id && item.frame.intersects(dirtyRect) && item.id != textID {
            EaselDrawing.draw(item, store: store)
        }
        if let draft {
            if draft.kind == .pen && original == nil {
                EaselDrawing.color(draft.color).setStroke()
                stroke.stroke()
            } else {
                EaselDrawing.draw(draft, store: store)
            }
        }
        if let item = draft ?? selected {
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(rect: item.frame.insetBy(dx: -2, dy: -2)).stroke()
            NSColor.controlAccentColor.setFill()
            for p in corners(item.frame) {
                NSBezierPath(ovalIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)).fill()
            }
        }
        NSColor.systemPink.setFill()
        for guide in guides { NSBezierPath(rect: guide).fill() }
    }

    private func corners(_ r: CGRect) -> [CGPoint] {
        [
            CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.minX, y: r.maxY),
            CGPoint(x: r.maxX, y: r.maxY),
        ]
    }

    func commit(_ item: EaselObject) {
        guard let doc, !doc.removed else { return }
        let old = item.id == boardID ? doc.titleObject : doc.objects.first { $0.id == item.id }
        var next = item
        next.frame.size.width = min(EaselDrawing.width, max(1, next.frame.width))
        next.frame.origin.x = min(EaselDrawing.width - next.frame.width, max(0, next.frame.minX))
        next.frame.origin.y = max(0, next.frame.minY)
        next.modified = max(Date(), (old?.modified ?? .distantPast).addingTimeInterval(0.000001))
        var changed = doc
        if item.id == boardID {
            changed.heading = next
            changed.title = next.text
            changed.modified = next.modified
        } else {
            changed.objects.removeAll { $0.id == item.id }
            changed.objects.append(next)
        }
        guard store.save(changed) else { return }
        var inverse = old ?? item
        if old == nil { inverse.removed = true }
        history.registerUndo(withTarget: self) { canvas in canvas.commit(inverse) }
        update()
        updateSelectionFrame()
    }

    func select(_ id: UUID?) {
        controls.selection = id
        updateSelectionFrame()
        if let selected { controls.color = selected.color }
        needsDisplay = true
    }
    func updateSelectionFrame() {
        guard let scroll = enclosingScrollView else { return }
        let frame = selected.flatMap { item -> CGRect? in
            let rect = convert(item.frame, to: scroll)
            guard scroll.bounds.intersects(rect) else { return nil }
            return scroll.isFlipped
                ? rect
                : CGRect(
                    x: rect.minX, y: scroll.bounds.height - rect.maxY,
                    width: rect.width, height: rect.height)
        }
        if controls.selectionFrame != frame { controls.selectionFrame = frame }
    }

    func textDidChange(_ notification: Notification) {
        guard let editor, var doc, !doc.removed else { return }
        editedText = true
        if let id = textID, id != boardID {
            guard let index = doc.objects.firstIndex(where: { $0.id == id && !$0.removed }) else { return }
            doc.objects[index].text = editor.string
            doc.objects[index].richText = editor.rtf(
                from: NSRange(location: 0, length: (editor.string as NSString).length))
            doc.objects[index].modified = Date()
            let h = editor.layoutManager.flatMap { manager in
                editor.textContainer.map { ceil(manager.usedRect(for: $0).height) + 6 }
            }
            if let h { doc.objects[index].frame.size.height = max(doc.objects[index].frame.height, h) }
        } else {
            doc.title = editor.string.isEmpty ? "Untitled Easel" : editor.string
            var title = doc.titleObject
            title.richText = editor.rtf(from: NSRange(location: 0, length: (editor.string as NSString).length))
            doc.heading = title
            doc.modified = Date()
        }
        store.save(doc)
    }

    func finishText() {
        guard let editor else { return }
        let before = initialTextObject
        initialTextObject = nil
        self.editor = nil
        textID = nil
        editor.delegate = nil
        editor.removeFromSuperview()
        if editedText, let before {
            history.registerUndo(withTarget: self) { canvas in canvas.commit(before) }
        }
        editedText = false
        needsDisplay = true
    }
    func textDidEndEditing(_ notification: Notification) { finishText() }

    func editText(_ item: EaselObject?) {
        finishText()
        guard let display = item ?? doc?.titleObject else { return }
        let field = NSTextView(frame: display.frame)
        field.string = item?.text ?? doc?.title ?? ""
        initialTextObject = display
        editedText = false
        field.font = NSFont.systemFont(ofSize: item?.fontSize ?? 26, weight: (item?.bold ?? true) ? .bold : .regular)
        field.textColor = item.map { EaselDrawing.color($0.color) } ?? .labelColor
        field.textStorage?.setAttributedString(EaselDrawing.attributed(display))
        field.alignment = display.id == boardID ? .center : .left
        field.importsGraphics = false
        field.isRichText = true
        field.allowsUndo = true
        field.isVerticallyResizable = true
        field.textContainer?.lineFragmentPadding = 0
        field.drawsBackground = false
        field.delegate = self
        editor = field
        textID = display.id
        select(display.id)
        addSubview(field)
        window?.makeFirstResponder(field)
        field.selectAll(nil)
    }

    private var insertPoint: CGPoint {
        CGPoint(x: min(visibleRect.midX - 115, EaselDrawing.width - 235), y: max(112, visibleRect.midY - 65))
    }
    func insertImage(_ image: NSImage, at point: CGPoint? = nil, clip: EaselClip? = nil) {
        do {
            let key = try store.add(image)
            let width = min(360, max(24, image.size.width))
            let h = width * image.size.height / max(1, image.size.width)
            var item = EaselObject(
                kind: clip == nil ? .image : .capture,
                frame: CGRect(origin: point ?? insertPoint, size: CGSize(width: width, height: h)))
            item.asset = key
            item.clip = clip
            commit(item)
            select(item.id)
        } catch { store.problem = error.localizedDescription }
    }

    func importImage() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        guard picker.runModal() == .OK, let url = picker.url, let image = NSImage(contentsOf: url) else { return }
        insertImage(image)
    }
    func duplicateSelection() {
        guard var item = selected else { return }
        item.id = UUID()
        item.created = Date()
        item.frame = item.frame.offsetBy(dx: item.frame.maxX + 16 <= EaselDrawing.width ? 16 : -16, dy: 16)
        commit(item)
        select(item.id)
    }
    func format(_ edit: (inout EaselObject) -> Void) {
        guard var item = selected else { return }
        finishText()
        if let latest = selected { item = latest }
        edit(&item)
        commit(item)
    }
    @objc func deleteSelection() {
        guard var item = selected else { return }
        item.removed = true
        commit(item)
        select(nil)
    }
    override func keyDown(with event: NSEvent) {
        if [51, 117].contains(event.keyCode) {
            deleteSelection()
            return
        }
        if event.keyCode == 53 {
            draft = nil
            controls.tool = .pointer
            select(nil)
            return
        }
        if let s = selected, [123, 124, 125, 126].contains(event.keyCode) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var item = s
            item.frame.origin.x = min(
                EaselDrawing.width - item.frame.width,
                max(0, item.frame.minX + (event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0)))
            item.frame.origin.y = max(
                0, item.frame.minY + (event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0))
            commit(item)
            return
        }
        super.keyDown(with: event)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard editor == nil, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z": if event.modifierFlags.contains(.shift) { history.redo() } else { history.undo() }
        case "c": copy(nil)
        case "x": cut(nil)
        case "d": duplicateSelection()
        case "v": paste(nil)
        case "r": refreshPlayers()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
    private static let objectType = NSPasteboard.PasteboardType("com.officecommun.search.easel-object")
    @objc func copy(_ sender: Any?) {
        guard let item = selected, let encoded = try? JSONEncoder().encode(item) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(encoded, forType: Self.objectType)
        if let key = item.asset, Easels.validAsset(key),
            let png = try? Data(contentsOf: store.assets.appendingPathComponent(key))
        {
            pb.setData(png, forType: .png)
        } else if !item.text.isEmpty {
            pb.setString(item.text, forType: .string)
        }
    }
    @objc func cut(_ sender: Any?) {
        copy(sender)
        deleteSelection()
    }
    @objc func paste(_ sender: Any?) { _ = importPasteboard(.general, at: insertPoint) }
    private func importPasteboard(_ pb: NSPasteboard, at point: CGPoint) -> Bool {
        if let data = pb.data(forType: Self.objectType),
            var item = try? JSONDecoder().decode(EaselObject.self, from: data)
        {
            if item.asset != nil {
                guard let png = pb.data(forType: .png), let image = NSImage(data: png) else { return false }
                do { item.asset = try store.add(image) } catch {
                    store.problem = error.localizedDescription
                    return false
                }
            }
            if let clip = item.clip, !["https", "http"].contains(clip.url.scheme?.lowercased() ?? "") { return false }
            item.id = UUID()
            item.created = Date()
            item.frame.origin = point
            commit(item)
            select(item.id)
            return true
        }
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            let url = files.first, let image = NSImage(contentsOf: url)
        {
            insertImage(image, at: point)
            return true
        }
        if let image = NSImage(pasteboard: pb) {
            insertImage(image, at: point)
            return true
        }
        guard let value = pb.string(forType: .URL) ?? pb.string(forType: .string), !value.isEmpty else { return false }
        let isURL = ["https", "http"].contains(URL(string: value)?.scheme?.lowercased() ?? "")
        var item = EaselObject(
            kind: isURL ? .link : .text, frame: CGRect(origin: point, size: CGSize(width: 260, height: 90)))
        if Self.video(value) != nil { item.frame.size = CGSize(width: 320, height: 180) }
        item.text = value
        item.color = "ink"
        if !isURL, let data = pb.data(forType: .rtf), let rich = NSAttributedString(rtf: data, documentAttributes: nil),
            rich.string == value
        {
            item.richText = data
        }
        commit(item)
        select(item.id)
        return true
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        importPasteboard(sender.draggingPasteboard, at: convert(sender.draggingLocation, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        finishText()
        window?.makeFirstResponder(self)
        start = convert(event.locationInWindow, from: nil)
        original = nil
        resizing = nil
        path.removeAll(keepingCapacity: true)
        stroke.removeAllPoints()
        draft = nil
        if controls.tool == .pointer {
            if let selected,
                let i = corners(selected.frame).firstIndex(where: { hypot($0.x - start.x, $0.y - start.y) < 8 })
            {
                original = selected
                resizing = (i % 2 == 0, i < 2)
                return
            }
            let hit =
                doc?.visible.last { $0.frame.insetBy(dx: -3, dy: -3).contains(start) }
                ?? doc.map(\.titleObject).flatMap { !$0.removed && $0.frame.contains(start) ? $0 : nil }
            select(hit?.id)
            original = hit
            if event.clickCount == 2 {
                if hit?.kind == .text {
                    editText(hit)
                } else if let hit, hit.kind == .link, let url = URL(string: hit.text) {
                    browser?.open(url, foreground: true)
                }

            }
        } else if controls.tool == .text {
            var item = EaselObject(kind: .text, frame: CGRect(origin: start, size: CGSize(width: 250, height: 56)))
            item.color = "ink"
            commit(item)
            controls.tool = .pointer
            select(item.id)
            editText(item)
        } else if let kind = EaselObject.Kind(rawValue: controls.tool.rawValue) {
            draft = EaselObject(kind: kind, frame: CGRect(origin: start, size: CGSize(width: 1, height: 1)))
            draft?.color = controls.color
            path = [start]
            stroke.lineWidth = 3
            stroke.lineCapStyle = .round
            stroke.lineJoinStyle = .round
            stroke.move(to: start)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard editor == nil else { return }
        autoscroll(with: event)
        var p = convert(event.locationInWindow, from: nil)
        p.x = min(EaselDrawing.width, max(0, p.x))
        p.y = max(0, p.y)
        guides = []
        if var item = original {
            let r = item.frame
            if let resizing {
                let anchor = CGPoint(x: resizing.left ? r.maxX : r.minX, y: resizing.top ? r.maxY : r.minY)
                var width = max(16, abs(anchor.x - p.x))
                width = min(width, resizing.left ? anchor.x : EaselDrawing.width - anchor.x)
                let height =
                    [.image, .capture].contains(item.kind)
                    ? width * r.height / max(1, r.width) : max(16, abs(anchor.y - p.y))
                item.frame = CGRect(
                    x: resizing.left ? anchor.x - width : anchor.x,
                    y: resizing.top ? max(0, anchor.y - height) : anchor.y, width: width, height: height)
            } else {
                var rect = r.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
                if !event.modifierFlags.contains(.option) {
                    snap(&rect, excluding: item.id)
                }
                rect.origin.x = max(0, min(EaselDrawing.width - rect.width, rect.minX))
                rect.origin.y = max(0, rect.minY)
                item.frame = rect
            }
            draft = item
        } else if var item = draft {
            if item.kind == .pen {
                guard let last = path.last, hypot(last.x - p.x, last.y - p.y) >= 1 else { return }
                path.append(p)
                stroke.line(to: p)
                item.frame = item.frame.union(CGRect(origin: p, size: CGSize(width: 1, height: 1)))
            } else {
                let r = CGRect(
                    x: min(start.x, p.x), y: min(start.y, p.y),
                    width: max(1, abs(p.x - start.x)), height: max(1, abs(p.y - start.y)))
                item.frame = r
                if item.kind == .arrow {
                    item.points = [start, p].map {
                        CGPoint(x: ($0.x - r.minX) / r.width, y: ($0.y - r.minY) / r.height)
                    }
                }
            }
            draft = item
        }
        needsDisplay = true
    }

    private func snap(_ rect: inout CGRect, excluding id: UUID) {
        let others = (doc?.visible ?? []) + (doc.map { [$0.titleObject] } ?? [])
        var x: (distance: CGFloat, guide: CGFloat, span: CGRect)?
        var y: (distance: CGFloat, guide: CGFloat, span: CGRect)?
        for item in others where item.id != id && !item.removed {
            let r = item.frame
            let span = rect.union(r)
            for (a, b) in zip([rect.minX, rect.midX, rect.maxX], [r.minX, r.midX, r.maxX]) {
                if abs(b - a) < min(5, abs(x?.distance ?? 5)) { x = (b - a, b, span) }
            }
            for (a, b) in zip([rect.minY, rect.midY, rect.maxY], [r.minY, r.midY, r.maxY]) {
                if abs(b - a) < min(5, abs(y?.distance ?? 5)) { y = (b - a, b, span) }
            }
        }
        if let x {
            rect.origin.x += x.distance
            guides.append(CGRect(x: x.guide, y: x.span.minY, width: 1, height: x.span.height))
        }
        if let y {
            rect.origin.y += y.distance
            guides.append(CGRect(x: y.span.minX, y: y.guide, width: y.span.width, height: 1))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard var item = draft else {
            original = nil
            return
        }
        if original == nil, item.kind == .pen {
            let r = item.frame
            item.points = path.map { CGPoint(x: ($0.x - r.minX) / r.width, y: ($0.y - r.minY) / r.height) }
            path.removeAll()
            stroke.removeAllPoints()
        }
        if original == nil, item.frame.width <= 2, item.frame.height <= 2 {
            item.frame.size = CGSize(width: 100, height: 70)
            if item.kind == .arrow { item.points = [.init(x: 0, y: 1), .init(x: 1, y: 0)] }
            if item.kind == .pen {
                item.frame.size = CGSize(width: 2, height: 2)
                item.points = [.zero, .init(x: 1, y: 1)]
            }
        }
        draft = nil
        original = nil
        guides = []
        resizing = nil
        commit(item)
        controls.tool = .pointer
        select(item.id)
    }

    func pause(_ id: UUID) {
        guard let player = players.removeValue(forKey: id) else { return }
        player.stop()
        controls.playing.remove(id)
    }
    func refreshPlayers() { players.values.forEach { $0.web.reload() } }
    func stopPlayers() { for id in Array(players.keys) { pause(id) } }
}
