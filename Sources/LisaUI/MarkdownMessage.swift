import SwiftUI

/// Foundation parses the blocks as well as the inline formatting. They are kept apart here, for SwiftUI to lay out
/// headings, list markers and tables.
struct MarkdownDocument {
    struct Block: Identifiable {
        let id: Int
        var text: AttributedString
        var kind: PresentationIntent.Kind = .paragraph
        var listDepth = 0
        var marker: String?
        var quoteDepth = 0
        var tableID: Int?
        var row = 0, column = 0
        var alignment: PresentationIntent.TableColumn.Alignment = .left
    }
    struct Section: Identifiable {
        let id: Int
        var blocks: [Block]
        var isTable: Bool { blocks.first?.tableID != nil }
    }
    let sections: [Section]

    init(_ source: String) {
        let parsed = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full))) ?? AttributedString(source)
        var sections: [Section] = [], seenItems: Set<Int> = []
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            var block = Block(id: components.first?.identity ?? sections.count, text: AttributedString(parsed[range]))
            block.text.presentationIntent = nil
            // Markdown joins lines split by a single newline; in a chat they are meant as separate lines.
            let breaks = block.text.runs.filter { $0.inlinePresentationIntent?.contains(.softBreak) == true }.map(\.range)
            for range in breaks.reversed() { block.text.replaceSubrange(range, with: AttributedString("\n")) }
            block.kind = components.first?.kind ?? .paragraph
            if case .codeBlock = block.kind, block.text.characters.last == "\n" { block.text.characters.removeLast() }
            // The innermost item and list come first.
            var item: (id: Int, ordinal: Int)?, ordered: Bool?, columns: [PresentationIntent.TableColumn] = []
            for component in components {
                switch component.kind {
                case .listItem(let ordinal): item = item ?? (component.identity, ordinal)
                case .orderedList: block.listDepth += 1; ordered = ordered ?? true
                case .unorderedList: block.listDepth += 1; ordered = ordered ?? false
                case .blockQuote: block.quoteDepth += 1
                case .table(let value): block.tableID = component.identity; columns = value
                case .tableHeaderRow: block.row = 0
                case .tableRow(let index): block.row = index
                case .tableCell(let index): block.column = index
                default: break
                }
            }
            if let item, seenItems.insert(item.id).inserted {
                block.marker = ordered == true ? "\(item.ordinal)." : "•"
            }
            if columns.indices.contains(block.column) { block.alignment = columns[block.column].alignment }
            if let table = block.tableID, sections.last?.id == table {
                sections[sections.count - 1].blocks.append(block)
            } else {
                sections.append(Section(id: block.tableID ?? block.id, blocks: [block]))
            }
        }
        self.sections = sections
    }
}

private let codeFont = Font.system(size: 13, design: .monospaced)

struct MarkdownMessage: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(MarkdownDocument(text).sections) { section in
                if section.isTable { MarkdownTable(cells: section.blocks) } else if let block = section.blocks.first { row(block) }
            }
        }
        .textSelection(.enabled)
    }

    private func row(_ block: MarkdownDocument.Block) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if block.listDepth > 0 {
                Text(block.marker ?? "").monospacedDigit().frame(minWidth: 22, alignment: .trailing).accessibilityHidden(block.marker == nil)
            }
            content(block).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(max(0, block.listDepth - 1) * 20 + block.quoteDepth * 14))
        .overlay(alignment: .leading) {
            if block.quoteDepth > 0 { RoundedRectangle(cornerRadius: 2).fill(.secondary.opacity(0.3)).frame(width: 3) }
        }
    }
    @ViewBuilder private func content(_ block: MarkdownDocument.Block) -> some View {
        switch block.kind {
        case .header(let level):
            Text(block.styled).id(block.text).font(.system(size: [22, 19, 16, 14][min(level, 4) - 1], weight: .semibold))
                .padding(.top, 6).accessibilityAddTraits(.isHeader)
        case .codeBlock(let language): CodeBlock(language: language ?? "", text: String(block.text.characters))
        case .thematicBreak: Divider().padding(.vertical, 4)
        default: Text(block.styled).id(block.text).lineSpacing(4)
        }
    }
}

private extension MarkdownDocument.Block {
    /// The text with its inline code set apart.
    var styled: AttributedString {
        var result = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = codeFont
            result[run.range].backgroundColor = .secondary.opacity(0.12)
        }
        return result
    }
}

private struct CodeBlock: View {
    let language, text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.caption).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: text, help: "Copy code")
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 5)
            Divider().opacity(0.6)
            ScrollView(.horizontal) {
                Text(Highlight.color(text, language: language)).font(codeFont).lineSpacing(3).fixedSize().padding(14)
            }
        }
        .panel()
    }
}

private struct MarkdownTable: View {
    let cells: [MarkdownDocument.Block]
    var body: some View {
        let columns = (cells.map(\.column).max() ?? 0) + 1, rows = (cells.map(\.row).max() ?? 0) + 1
        // Empty cells have no block: lay out the whole rectangle.
        let blocks = Dictionary(cells.map { ($0.row * columns + $0.column, $0) }) { first, _ in first }
        let table = TableLayout(columns: columns) {
            ForEach(0..<rows * columns, id: \.self) { cell(blocks[$0], header: $0 < columns) }
        }
        if columns <= 6 { table.panel() } else { ScrollView(.horizontal) { table.frame(width: CGFloat(columns) * 130) }.panel() }
    }
    private func cell(_ block: MarkdownDocument.Block?, header: Bool) -> some View {
        let (text, frame): (TextAlignment, Alignment) = switch block?.alignment {
        case .center: (.center, .top)
        case .right: (.trailing, .topTrailing)
        default: (.leading, .topLeading)
        }
        return Text(block?.styled ?? "").font(.system(size: 13, weight: header ? .semibold : .regular)).lineSpacing(3).multilineTextAlignment(text)
            .padding(.horizontal, 14).padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frame)
            .background { Rectangle().fill(.primary.opacity(header ? 0.04 : 0)) }
            .overlay(alignment: .top) { if !header { Rectangle().fill(.primary.opacity(0.08)).frame(height: 1) } }
    }
}

/// A table as wide as the message. Narrow columns keep their text on one line and the wide ones share the rest.
/// Subviews are the cells, row after row.
private struct TableLayout: Layout {
    let columns: Int

    private func widths(_ cells: Subviews, total: CGFloat) -> [CGFloat] {
        var ideal = [CGFloat](repeating: 0, count: columns)
        for (i, cell) in cells.enumerated() { ideal[i % columns] = max(ideal[i % columns], cell.sizeThatFits(.unspecified).width.rounded(.up)) }
        let sum = ideal.reduce(0, +)
        if sum <= total { return ideal.map { $0 + (total - sum) / CGFloat(columns) } }
        var widths = ideal, left = total, open = Set(0..<columns)
        while !open.isEmpty {
            let share = left / CGFloat(open.count)
            let narrow = open.filter { ideal[$0] <= share }
            if narrow.isEmpty { for i in open { widths[i] = share }; break }
            for i in narrow { left -= ideal[i]; open.remove(i) }
        }
        return widths
    }
    private func heights(_ cells: Subviews, _ widths: [CGFloat]) -> [CGFloat] {
        stride(from: 0, to: cells.count, by: columns).map { row in
            (0..<columns).map { cells[row + $0].sizeThatFits(ProposedViewSize(width: widths[$0], height: nil)).height }.max() ?? 0
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.replacingUnspecifiedDimensions(by: CGSize(width: columnWidth, height: 0)).width
        guard total.isFinite, total > 0 else { return CGSize(width: max(0, min(total, columnWidth)), height: 0) }
        return CGSize(width: total, height: heights(subviews, widths(subviews, total: total)).reduce(0, +))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = widths(subviews, total: bounds.width)
        var y = bounds.minY
        for (row, height) in heights(subviews, widths).enumerated() {
            var x = bounds.minX
            for column in 0..<columns {
                subviews[row * columns + column].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: widths[column], height: height))
                x += widths[column]
            }
            y += height
        }
    }
}
