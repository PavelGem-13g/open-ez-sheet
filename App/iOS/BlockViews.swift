import SwiftUI
import UIKit
import EZSheetCore

struct BlocksView: View {
    @EnvironmentObject private var model: AppModel
    let blocks: [Block]
    let subjectId: String
    let settings: ReadingSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block, subjectId: subjectId, settings: settings)
            }
        }
    }
}

struct BlockView: View {
    @EnvironmentObject private var model: AppModel
    let block: Block
    let subjectId: String
    let settings: ReadingSettings

    var body: some View {
        switch block {
        case .paragraph(let spans):
            Text(styledSpans(spans, size: settings.fontSize))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        case .list(let list):
            ListBlockView(list: list, settings: settings)
        case .code(let text, let language):
            CodeBlockView(text: text, language: language, fontSize: max(11, settings.fontSize - 1))
        case .table(let table):
            MatrixTableView(table: table, fontSize: settings.fontSize)
        case .image(let assetId, let alt, _, _):
            ImageBlockView(subjectId: subjectId, assetId: assetId, alt: alt, fontSize: settings.fontSize)
        case .equation(let text, let latex, _):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("ƒ")
                    .italic()
                    .foregroundStyle(.secondary)
                Text(latex ?? text)
                    .font(.system(size: settings.fontSize, design: .serif))
                    .italic()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        case .unsupported(let kind, let altText, _):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(EZLF("Неподдерживаемый объект: %@", kind))
                        .font(.system(size: max(11, settings.fontSize - 1)))
                        .foregroundStyle(.secondary)
                    if let altText, !altText.isEmpty {
                        Text(altText)
                            .font(.system(size: max(11, settings.fontSize - 1)))
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

func styledSpans(_ spans: [InlineSpan], size: Double) -> AttributedString {
    var result = AttributedString()
    for span in spans {
        var piece = AttributedString(span.text)
        var font = Font.system(
            size: CGFloat(size),
            weight: span.bold == true ? .bold : .regular,
            design: span.code == true ? .monospaced : .default
        )
        if span.italic == true {
            font = font.italic()
        }
        piece.font = font
        if span.underline == true { piece.underlineStyle = .single }
        if span.strike == true { piece.strikethroughStyle = .single }
        if span.code == true {
            piece.foregroundColor = .accentColor
            piece.backgroundColor = Color.accentColor.opacity(0.12)
        }
        if let link = span.link, let url = URL(string: link) {
            piece.link = url
            piece.foregroundColor = .accentColor
            piece.underlineStyle = .single
        }
        if let footnoteId = span.footnoteId,
           let encoded = footnoteId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ezsheet-footnote:///note/\(encoded)") {
            piece.link = url
            piece.foregroundColor = .accentColor
            piece.underlineStyle = .single
        }
        if let baseline = span.baseline {
            piece.baselineOffset = baseline > 0 ? CGFloat(size * 0.35) : -CGFloat(size * 0.12)
        }
        result.append(piece)
    }
    return result
}

struct ListBlockView: View {
    let list: ListBlock
    let settings: ReadingSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(marker(for: item, index: index))
                        .font(.system(size: settings.fontSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 16, alignment: .leading)
                    Text(styledSpans(item.spans, size: settings.fontSize))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(item.level) * 16)
            }
        }
    }

    private func marker(for item: ListItem, index: Int) -> String {
        if list.ordered { return "\(index + 1)." }
        if let marker = item.marker, !marker.isEmpty { return marker }
        return item.level == 0 ? "•" : "◦"
    }
}

struct CodeBlockView: View {
    let text: String
    let language: String?
    let fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let language, !language.isEmpty {
                Text(language.uppercased())
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: true) {
                Text(text)
                    .font(.system(size: CGFloat(fontSize), design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(Color.secondary.opacity(0.11))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct MatrixTableView: View {
    let table: TableBlock
    let fontSize: Double

    var body: some View {
        let rows: [EZSheetCore.TableRow] = (table.header.map { [$0] } ?? []) + table.rows
        let hasHeader = table.header != nil
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                            Text(styledSpans(cell.spans, size: fontSize))
                                .frame(minWidth: 110, maxWidth: 220, alignment: .leading)
                                .padding(6)
                                .background(hasHeader && rowIndex == 0 ? Color.secondary.opacity(0.2) : Color.clear)
                                .overlay(
                                    Rectangle()
                                        .stroke(Color.secondary.opacity(0.3), lineWidth: 0.5)
                                )
                        }
                    }
                }
            }
            .background(Color.secondary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 0.5)
        )
    }
}

struct ImageBlockView: View {
    @EnvironmentObject private var model: AppModel
    let subjectId: String
    let assetId: String
    let alt: String?
    let fontSize: Double
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if failed {
                Label(alt?.isEmpty == false ? (alt ?? EZL("Изображение недоступно")) : EZL("Изображение недоступно"), systemImage: "photo")
                    .font(.system(size: max(11, fontSize - 1)))
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(10)
            }
        }
        .task(id: assetId) {
            guard let data = try? model.store.assetData(subjectId: subjectId, assetId: assetId),
                  let decoded = UIImage(data: data) else {
                failed = true
                return
            }
            image = decoded
            failed = false
        }
    }
}
