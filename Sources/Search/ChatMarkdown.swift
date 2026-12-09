import SwiftUI

/// Assistant replies share the reader's Markdown blocks. Each table and code
/// block scrolls within the transcript, including while its last row arrives.
struct ChatMarkdown: View, Equatable {
    let source: String
    let liquid: Bool

    var body: some View {
        ChatBlocks(blocks: Markdown.chatBlocks(source), liquid: liquid)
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
