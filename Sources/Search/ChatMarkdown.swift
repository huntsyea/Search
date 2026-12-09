import SwiftUI

/// Assistant replies share the reader's Markdown blocks. Each table and code
/// block scrolls within the transcript, including while its last row arrives.
struct ChatMarkdown: View, Equatable {
    let source: String
    let liquid: Bool

    var body: some View {
        ChatBlocks(blocks: ChatMarkdown.blocks(source), liquid: liquid)
            .font(.system(size: 13))
            .foregroundStyle(Palette.ink)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu {
                Button("Copy Markdown") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                }
            }
    }

    /// A reply's blocks: everything up to its last finished block is parsed
    /// once, and a reply still arriving parses again only its unfinished tail
    /// (`ChatParse`), not the whole of it.
    static func blocks(_ source: String) -> [Markdown.Block] { ChatParse.shared.blocks(of: source) }

    /// Where a reply stops being finished blocks and starts the block it is
    /// still writing: the start of a whole line at the margin, after a blank
    /// line, outside any code fence, when it begins a block of its own — not a
    /// list's next item, and no list still taking lines. Splitting there parses
    /// to the same blocks as the whole.
    ///
    /// Correctness comes before splitting, so a place has to be provable rather
    /// than likely. A line indented from the margin is the one thing that can't
    /// be read from here: a blank line above it doesn't end the item it may be
    /// carrying on, nor the quote or paragraph it may belong to, and a fence
    /// indented under one is that block's code, not the top level's. Such a line
    /// ends the search, so a reply with one in it parses whole from there on
    /// rather than take a chance on where its blocks begin and end. Inside a
    /// fence, where the parser reads no blocks at all, indentation means nothing.
    ///
    /// The lines read here are the parser's own (`Markdown.chatBlocks`): split
    /// where a character is a newline — `\r\n`, `\r`, `\u{0085}`, `\u{2028}`
    /// and `\u{2029}` as much as `\n` — and trimmed of `.whitespaces`, which
    /// is every Unicode space, a no-break space at the margin as much as a
    /// space. Both matter to the answer: a line behind one of those is a fence
    /// to the parser, so a search that read it as a line of text would break a
    /// reply where the parser keeps a block.
    static func boundary(_ text: Substring) -> String.Index? {
        var at: String.Index?
        var index = text.startIndex
        var fence: String?
        var blank = false
        while index < text.endIndex {
            let start = index
            var end = index
            while end < text.endIndex, !text[end].isNewline { end = text.index(after: end) }
            let raw = text[start..<end]
            let line = Self.trimmed(raw)
            // A line is only a place between blocks once it is whole: a last one
            // still arriving may yet grow into something else.
            let whole = end < text.endIndex
            index = whole ? text.index(after: end) : text.endIndex

            // Inside a fence the parser reads no blocks at all: no line in it is
            // a place between them, and none begins or ends one.
            if let open = fence {
                // Closed by a run of its own mark only, as the parser closes it.
                if line.hasPrefix(open), line.allSatisfy({ $0 == open.first }) { fence = nil }
                blank = false
                continue
            }
            if line.isEmpty {
                blank = true
                continue
            }
            // Indented from the margin, and not in a fence: see above. Nothing
            // after it can be told apart, so what was found before it stands.
            // Match Foundation's `.whitespaces` (not Swift's `isWhitespace`,
            // which excludes e.g. U+200B), the exact set `Markdown.chatBlocks`
            // trims.
            guard let first = raw.unicodeScalars.first, !CharacterSet.whitespaces.contains(first) else { break }
            if let opens = Self.fence(line) {
                // A fence at the margin, after a blank line, begins a block of its
                // own: everything before it is read the same either way.
                if blank, whole { at = start }
                blank = false
                fence = opens
                continue
            }
            // A whole line at the margin, after a blank line, that begins a block
            // of its own. One beginning a list item is not: the blank line above it
            // may be inside a loose list that carries on with it.
            if blank, whole, !Self.marker(line) { at = start }
            blank = false
        }
        return at
    }

    /// A line without the whitespace around it: the parser trims a line of
    /// Foundation `.whitespaces` (which includes U+00A0, U+200B, U+2003,
    /// U+3000, etc.), so use `.whitespaces` directly here too.
    static func trimmed(_ line: Substring) -> Substring {
        var scalars = line.unicodeScalars[...]
        while let first = scalars.first, CharacterSet.whitespaces.contains(first) { scalars = scalars.dropFirst() }
        while let last = scalars.last, CharacterSet.whitespaces.contains(last) { scalars = scalars.dropLast() }
        return Substring(scalars)
    }

    /// The run of the code fence `line` opens, as the parser reads one: ``` or
    /// ~~~, and the language after it (not with a backtick in it).
    static func fence(_ line: Substring) -> String? {
        for mark in ["```", "~~~"] where line.hasPrefix(mark) {
            let run = String(line.prefix(while: { $0 == mark.first }))
            let info = line.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
            if mark == "```", info.contains("`") { return nil }
            return run
        }
        return nil
    }

    /// Whether a line begins a list item, as the parser reads one: a mark, or a
    /// number and its delimiter, then a space. A blank line before such a line
    /// may be inside a loose list, so it is no place to break the reply.
    static func marker(_ line: Substring) -> Bool {
        guard let first = line.first else { return false }
        var rest = line.dropFirst()
        if "-*+".contains(first) {
            return rest.isEmpty || rest.first == " " || rest.first == "\t"
        }
        let digits = line.prefix(while: \.isASCII).prefix(while: \.isNumber)
        guard (1...9).contains(digits.count), let delimiter = line.dropFirst(digits.count).first,
              delimiter == "." || delimiter == ")" else { return false }
        rest = line.dropFirst(digits.count + 1)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }
}

/// The blocks of a reply as it streams: the finished ones kept, so a delta
/// after them parses only what is new rather than the whole reply again. The
/// blocks are the same as `Markdown.chatBlocks` answers for the whole text.
private final class ChatParse: @unchecked Sendable {
    static let shared = ChatParse()

    private let lock = NSLock()
    /// The finished blocks of the last reply, and the text they came from.
    private var finished = ""
    private var blocks: [Markdown.Block] = []

    func blocks(of source: String) -> [Markdown.Block] {
        lock.lock()
        defer { lock.unlock() }
        // A reply that carries on from the one parsed before it — the same one,
        // a word later — keeps what was parsed; anything else starts again.
        let beginning = source.hasPrefix(finished) ? finished : ""
        var head = beginning.isEmpty ? [] : blocks
        let tail = source.dropFirst(beginning.count)
        // The tail's finished blocks now, and the block it is still writing
        // parsed as it stands.
        let end = ChatMarkdown.boundary(tail) ?? tail.startIndex
        let done = String(tail[..<end])
        if !done.isEmpty { head += Markdown.chatBlocks(done) }
        finished = beginning + done
        blocks = head
        let rest = tail[end...]
        return rest.isEmpty ? head : head + Markdown.chatBlocks(String(rest))
    }
}

private struct ChatBlocks: View {
    let blocks: [Markdown.Block]
    let liquid: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                block(blocks[index])
            }
        }
    }

    @ViewBuilder private func block(_ block: Markdown.Block) -> some View {
        switch block {
        case let .heading(level, value):
            inline(value)
                .font(.system(size: level == 1 ? 18 : level == 2 ? 16 : 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(value):
            inline(value).fixedSize(horizontal: false, vertical: true)
        case let .html(value):
            Text(verbatim: value)
        case let .code(_, value):
            ScrollView(.horizontal) {
                Text(verbatim: value)
                    .font(.system(size: 12, design: .monospaced))
                    .fixedSize()
                    .padding(10)
            }
            .background { surface }
        case let .quote(children):
            ChatBlocks(blocks: children, liquid: liquid)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(Palette.hairline).frame(width: 2) }
        case let .list(ordered, start, items, checks, _):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let checked = checks[i] {
                            Image(systemName: checked ? "checkmark.square" : "square")
                                .accessibilityLabel(checked ? "Checked" : "Unchecked")
                        } else {
                            Text(verbatim: ordered ? "\(start + i)." : "•")
                        }
                        ChatBlocks(blocks: items[i], liquid: liquid)
                    }
                }
            }
        case .rule:
            Divider()
        case let .table(head, aligns, rows):
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                    row(head, aligns: aligns).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(rows.indices, id: \.self) { i in
                        row(rows[i], aligns: aligns)
                    }
                }
                .font(.system(size: 12))
                .padding(10)
            }
            .background { surface }
        }
    }

    private func row(_ cells: [String], aligns: [String?]) -> some View {
        GridRow(alignment: .top) {
            ForEach(aligns.indices, id: \.self) { i in
                let (text, cell) = Self.alignment(aligns[i])
                inline(i < cells.count ? cells[i] : "")
                    .multilineTextAlignment(text)
                    .frame(maxWidth: 160, alignment: cell)
                    .fixedSize(horizontal: false, vertical: true)
                    .gridColumnAlignment(cell.horizontal)
            }
        }
    }

    private static func alignment(_ value: String?) -> (TextAlignment, Alignment) {
        switch value {
        case "right": (.trailing, .trailing)
        case "center": (.center, .center)
        default: (.leading, .leading)
        }
    }

    private var surface: some View {
        GlassControlSurface(shape: RoundedRectangle(cornerRadius: 9), liquid: liquid)
    }

    private func inline(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let string = (try? AttributedString(markdown: value, options: options)) ?? AttributedString(value)
        return Text(string)
    }
}
