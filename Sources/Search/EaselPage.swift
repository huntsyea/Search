import AppKit
import SwiftUI

@MainActor
struct EaselPage: View {
    @ObservedObject var browser: Browser
    var store: Easels
    let detail: String?
    @State private var deleting: EaselDocument?

    var body: some View {
        Group {
            if let detail {
                if let id = UUID(uuidString: detail), let board = store.documents[id], !board.removed {
                    EaselEditor(browser: browser, store: store, board: board).id(board.id)
                } else {
                    ContentUnavailableView(
                        "Easel unavailable", systemImage: "rectangle.slash",
                        description: Text("Open Easels to choose a board in this profile."))
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("Easels").font(.largeTitle.bold())
                        Spacer()
                        Button("New Easel", systemImage: "plus", action: browser.newEasel)
                    }
                    if store.boards.isEmpty {
                        ContentUnavailableView(
                            "No Easels yet", systemImage: "scribble",
                            description: Text("Create a board to write, draw, or collect things from the web."))
                    } else {
                        ScrollView {
                            LazyVGrid(
                                columns: [GridItem(.adaptive(minimum: 170, maximum: 260))], alignment: .leading,
                                spacing: 18
                            ) {
                                ForEach(store.boards) { doc in
                                    Button {
                                        browser.show(InternalPage(.easels, doc.id.uuidString))
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            EaselThumbnail(doc: doc, store: store)
                                            Text(doc.title).font(.headline).lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("Rename…") {
                                            let field = NSTextField(string: doc.title)
                                            field.frame.size = CGSize(width: 240, height: 24)
                                            let prompt = NSAlert()
                                            prompt.messageText = "Rename Easel"
                                            prompt.accessoryView = field
                                            prompt.addButton(withTitle: "Save")
                                            prompt.addButton(withTitle: "Cancel")
                                            if prompt.runModal() == .alertFirstButtonReturn {
                                                store.change(doc.id) {
                                                    $0.title =
                                                        field.stringValue.isEmpty ? "Untitled Easel" : field.stringValue
                                                    $0.heading?.richText = nil
                                                    $0.modified = Date()
                                                }
                                            }
                                        }
                                        Button("Duplicate") {
                                            if let id = store.make(copy: doc) {
                                                browser.show(InternalPage(.easels, id.uuidString))
                                            }
                                        }
                                        Button("Export PNG…") { Self.export(doc, store: store) }
                                        Button("Delete…", role: .destructive) { deleting = doc }
                                    }
                                }
                            }
                        }
                    }
                }.padding(24)
            }
        }
        .alert(
            "Delete this Easel?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { doc in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                store.change(doc.id) {
                    $0.removed = true
                    $0.modified = Date()
                }
            }
        } message: { doc in
            Text(doc.title)
        }
        .alert("Easels", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") { store.problem = nil }
        } message: {
            Text(store.problem ?? "")
        }
    }

    static func export(_ doc: EaselDocument, store: Easels) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = doc.title + ".png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let rep = EaselDrawing.image(doc, store: store)?.representations.first as? NSBitmapImageRep,
                let data = rep.representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url, options: .atomic)
        } catch { store.problem = error.localizedDescription }
    }
}

private struct EaselThumbnail: View {
    let doc: EaselDocument
    let store: Easels
    @State private var preview: NSImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Palette.wash)
            if let preview { Image(nsImage: preview).resizable().scaledToFit() }
        }.frame(height: 110)
            .task(id: doc) { preview = EaselDrawing.image(doc, store: store, scale: 0.25) }
    }
}

private struct EaselEditor: View {
    @ObservedObject var browser: Browser
    var store: Easels
    let board: EaselDocument
    @StateObject private var controls = EaselControls()
    @Environment(\.accessibilityReduceTransparency) private var reduce
    var selected: EaselObject? {
        controls.selection == board.id && !board.titleObject.removed
            ? board.titleObject : board.objects.first { !$0.removed && $0.id == controls.selection }
    }
    var liquid: Bool { browser.glassy && browser.prefs.glassStyle == .liquid && !reduce }

    var body: some View {
        // Read so a picture that lands after the page was drawn — another
        // Mac's sync, or an agent's capture (Easels.noteAssetsChanged) —
        // makes the canvas draw again.
        let _ = store.assetVersion
        ZStack(alignment: .bottomLeading) {
            SpaceWash(look: browser.wash).allowsHitTesting(false)
            EaselViewport(browser: browser, store: store, id: board.id, controls: controls)
            if let selected, let frame = controls.selectionFrame {
                GeometryReader { geometry in
                    HStack(spacing: 5) {
                        if selected.kind == .text {
                            icon("textformat.size.smaller", "Smaller text") {
                                controls.canvas?.format {
                                    $0.fontSize = max(10, $0.fontSize - 2)
                                    $0.richText = nil
                                }
                            }
                            Menu {
                                ForEach(["System", "Serif", "Mono", "Rounded"], id: \.self) { family in
                                    Button(family) {
                                        controls.canvas?.format {
                                            $0.family = family
                                            $0.richText = nil
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "textformat")
                            }.fixedSize().help("Font")
                            icon("bold", "Bold") {
                                controls.canvas?.format {
                                    $0.bold.toggle()
                                    $0.richText = nil
                                }
                            }
                            icon("italic", "Italic") {
                                controls.canvas?.format {
                                    $0.italic.toggle()
                                    $0.richText = nil
                                }
                            }
                            icon("textformat.size.larger", "Larger text") {
                                controls.canvas?.format {
                                    $0.fontSize = min(96, $0.fontSize + 2)
                                    $0.richText = nil
                                }
                            }
                        }
                        if [.text, .pen, .rectangle, .ellipse, .arrow].contains(selected.kind) {
                            Menu {
                                ForEach(EaselDrawing.colors, id: \.self) { name in
                                    Button(name.capitalized) {
                                        controls.color = name
                                        controls.canvas?.format { $0.color = name }
                                    }
                                }
                            } label: {
                                Image(systemName: "paintpalette")
                            }.fixedSize().help("Color")
                        }
                        if selected.clip != nil || EaselCanvas.video(selected.text) != nil {
                            let playing = controls.playing.contains(selected.id)
                            icon(playing ? "pause.fill" : "play.fill", playing ? "Pause" : "Play") {
                                controls.canvas?.play(selected)
                            }
                        }
                        if let url = selected.clip?.url ?? (selected.kind == .link ? URL(string: selected.text) : nil) {
                            icon("arrow.up.right.square", "Open source") { browser.open(url, foreground: true) }
                            icon("link", "Copy source URL") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            }
                            if selected.clip != nil {
                                icon("viewfinder", "Recapture region") {
                                    browser.recaptureEasel(board: board.id, item: selected.id, url: url)
                                }
                            }
                        }
                        if selected.id != board.id {
                            Menu {
                                Button("Bring to Front") {
                                    controls.canvas?.format {
                                        $0.layer = (board.visible.compactMap(\.layer).max() ?? 0) + 1
                                    }
                                }
                                Button("Send to Back") {
                                    controls.canvas?.format {
                                        $0.layer = (board.visible.compactMap(\.layer).min() ?? 0) - 1
                                    }
                                }
                            } label: {
                                Image(systemName: "square.3.layers.3d")
                            }.fixedSize().help("Arrange")
                        }
                        icon("trash", "Delete object") { controls.canvas?.deleteSelection() }
                    }
                    .padding(5)
                    .background { GlassControlSurface(shape: RoundedRectangle(cornerRadius: 9), liquid: liquid) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, max(8, min(frame.minX, geometry.size.width - 300)))
                    .offset(y: max(6, min(frame.maxY + 8, geometry.size.height - 100)))
                }
            }
            HStack(spacing: 3) {
                ForEach(EaselTool.allCases, id: \.self) { tool in
                    icon(tool.icon, tool.rawValue.capitalized) {
                        controls.canvas?.finishText()
                        if tool == .image {
                            controls.canvas?.importImage()
                        } else {
                            controls.tool = tool
                            if tool != .pointer { controls.canvas?.select(nil) }
                        }
                    }.background {
                        if controls.tool == tool {
                            RoundedRectangle(cornerRadius: 5).fill(.selection.opacity(0.35))
                        }
                    }
                }
                Divider().frame(height: 18)
                icon("plus.square.on.square", "Duplicate object") { controls.canvas?.duplicateSelection() }
                    .disabled(selected == nil)
                Menu {
                    Button("Open Easels") { browser.show(InternalPage(.easels)) }
                    Button(browser.prefs.splitView ? "Open Split View" : "Enable and Open Split View") {
                        if !browser.prefs.splitView { browser.prefs.splitView = true }
                        browser.startSplit()
                    }
                    Button("Refresh Live Captures") { controls.canvas?.refreshPlayers() }
                    Button("Export PNG…") { EaselPage.export(board, store: store) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.fixedSize().help("Easel actions")
            }.padding(5).background { GlassControlSurface(shape: RoundedRectangle(cornerRadius: 9), liquid: liquid) }
                .padding(10)
        }
        .onReceive(NotificationCenter.default.publisher(for: .easelReload)) { note in
            if let owner = note.object as? Browser, owner === browser, owner.active?.page?.detail == board.id.uuidString
            {
                controls.canvas?.refreshPlayers()
            }
        }
    }

    private func icon(_ image: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: image).frame(width: 25, height: 25).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(title).help(title)
    }
}

extension Notification.Name { static let easelReload = Notification.Name("SearchEaselReload") }

private final class EaselScrollView: NSScrollView {
    private var fitted: CGFloat = 1
    override func setFrameSize(_ newSize: NSSize) {
        let wasFitted = abs(magnification - fitted) < 0.015
        let top = documentVisibleRect.minY
        super.setFrameSize(newSize)
        guard documentView != nil, contentSize.width > 0 else { return }
        fitted = min(maxMagnification, max(minMagnification, contentSize.width / EaselDrawing.width))
        if wasFitted && abs(magnification - fitted) > 0.001 {
            magnification = fitted
            documentView?.scroll(CGPoint(x: 0, y: top))
        }
    }
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        DispatchQueue.main.async { [weak self] in (self?.documentView as? EaselCanvas)?.updateSelectionFrame() }
    }

    func fit() {
        guard contentSize.width > 0 else { return }
        fitted = min(maxMagnification, max(minMagnification, contentSize.width / EaselDrawing.width))
        magnification = fitted
        documentView?.scroll(.zero)
    }
}

private struct EaselViewport: NSViewRepresentable {
    let browser: Browser
    var store: Easels
    let id: UUID
    let controls: EaselControls
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = EaselScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.25
        scroll.maxMagnification = 4
        let canvas = EaselCanvas(store: store, id: id, controls: controls, browser: browser)
        scroll.documentView = canvas
        controls.canvas = canvas
        DispatchQueue.main.async { [weak canvas, weak scroll] in
            guard let canvas, let scroll else { return }
            scroll.fit()
            canvas.update()
            if browser.easelTitleFocus == id {
                browser.easelTitleFocus = nil
                canvas.editText(nil)
            }
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) { (scroll.documentView as? EaselCanvas)?.update() }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        let canvas = scroll.documentView as? EaselCanvas
        canvas?.finishText()
        canvas?.stopPlayers()
    }
}

extension Browser {
    func recaptureEasel(board: UUID, item: UUID, url: URL) {
        let tab = open(url, foreground: true)
        Task { @MainActor [weak self, weak tab] in
            for _ in 0..<100 {
                guard let self, let tab, self.active === tab else { return }
                if !tab.loading, tab.built?.url != nil, tab.built?.window != nil {
                    EaselCapture.begin(in: self, target: (board, item))
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }
}
