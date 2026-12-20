import SwiftUI
import UIKit
import EZSheetCore

struct WatchBlocksView: View {
    let blocks: [Block]
    let subjectId: String
    let settings: ReadingSettings
    var imageDataLoader: (String, String) -> Data? = { _, _ in nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                WatchBlockView(block: block, subjectId: subjectId, settings: settings, imageDataLoader: imageDataLoader)
            }
        }
    }
}

struct WatchBlockView: View {
    let block: Block
    let subjectId: String
    let settings: ReadingSettings
    var imageDataLoader: (String, String) -> Data? = { _, _ in nil }

    var body: some View {
        switch block {
        case .paragraph(let spans):
            Text(watchStyledSpans(spans, size: settings.fontSize))
                .fixedSize(horizontal: false, vertical: true)
        case .list(let list):
            WatchListBlockView(list: list, settings: settings)
        case .code(let text, _):
            WatchCodeBlockView(text: text, fontSize: max(11, settings.fontSize - 1))
        case .table(let table):
            WatchTableBlockView(table: table, settings: settings)
        case .image(let assetId, let alt, _, _):
            WatchImageBlockView(subjectId: subjectId, assetId: assetId, alt: alt, fontSize: settings.fontSize, loadData: imageDataLoader)
        case .equation(let text, let latex, _):
            Text("ƒ " + (latex ?? text))
                .font(.system(size: settings.fontSize, design: .serif))
                .italic()
                .fixedSize(horizontal: false, vertical: true)
        case .unsupported(let kind, let altText, _):
            VStack(alignment: .leading, spacing: 2) {
                Label(EZLF("Объект: %@", kind), systemImage: "exclamationmark.triangle")
                    .font(.system(size: max(11, settings.fontSize - 2)))
                    .foregroundStyle(.secondary)
                if let altText, !altText.isEmpty {
                    Text(altText)
                        .font(.system(size: max(11, settings.fontSize - 1)))
                }
            }
        }
    }
}

func watchStyledSpans(_ spans: [InlineSpan], size: Double) -> AttributedString {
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
            piece.backgroundColor = Color.accentColor.opacity(0.18)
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

struct WatchListBlockView: View {
    let list: ListBlock
    let settings: ReadingSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(marker(for: item, index: index))
                        .font(.system(size: settings.fontSize, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 10, alignment: .leading)
                    Text(watchStyledSpans(item.spans, size: settings.fontSize))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(item.level) * 10)
            }
        }
    }

    private func marker(for item: ListItem, index: Int) -> String {
        if list.ordered { return "\(index + 1)." }
        if let marker = item.marker, !marker.isEmpty { return marker }
        return item.level == 0 ? "•" : "◦"
    }
}

struct WatchCodeBlockView: View {
    let text: String
    let fontSize: Double

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Text(text)
                .font(.system(size: CGFloat(fontSize), design: .monospaced))
                .fixedSize(horizontal: true, vertical: false)
                .padding(6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("watch.code")
    }
}

struct WatchTableBlockView: View {
    let table: TableBlock
    let settings: ReadingSettings
    @State private var matrixMode: Bool

    init(table: TableBlock, settings: ReadingSettings, initialMatrixMode: Bool = false) {
        self.table = table
        self.settings = settings
        _matrixMode = State(initialValue: initialMatrixMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                matrixMode.toggle()
            } label: {
                Label(EZL(matrixMode ? "Карточки" : "Матрица"), systemImage: matrixMode ? "list.bullet.rectangle" : "tablecells")
                    .font(.system(size: max(11, settings.fontSize - 3), weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .accessibilityIdentifier("watch.table.toggle")

            if matrixMode {
                matrixView
                    .accessibilityIdentifier("watch.table.matrix")
            } else {
                cardView
                    .accessibilityIdentifier("watch.table.cards")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cardView: some View {
        let rows = table.rows
        let headers = table.header?.cells ?? []
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(row.cells.enumerated()), id: \.offset) { cellIndex, cell in
                        VStack(alignment: .leading, spacing: 1) {
                            if !headers.isEmpty {
                                Text(headerLabel(headers, cellIndex))
                                    .font(.system(size: max(11, settings.fontSize - 4), weight: .semibold))
                                    .foregroundStyle(.secondary)
                            } else if table.columnCount > 1 {
                                Text(EZLF("Столбец %ld", Int64(cellIndex + 1)))
                                    .font(.system(size: max(11, settings.fontSize - 4), weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            if cell.plainText.isEmpty {
                                Text(" ")
                                    .font(.system(size: settings.fontSize))
                            } else {
                                Text(watchStyledSpans(cell.spans, size: settings.fontSize))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func headerLabel(_ headers: [TableCell], _ index: Int) -> String {
        guard index < headers.count else { return EZLF("Столбец %ld", Int64(index + 1)) }
        let text = headers[index].plainText
        return text.isEmpty ? EZLF("Столбец %ld", Int64(index + 1)) : text
    }

    private var matrixView: some View {
        let rows: [EZSheetCore.TableRow] = (table.header.map { [$0] } ?? []) + table.rows
        let hasHeader = table.header != nil
        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                            Group {
                                if cell.plainText.isEmpty {
                                    Text(" ")
                                } else {
                                    Text(watchStyledSpans(cell.spans, size: max(11, settings.fontSize - 1)))
                                }
                            }
                            .frame(minWidth: 76, maxWidth: 130, alignment: .leading)
                            .padding(4)
                            .background(hasHeader && rowIndex == 0 ? Color.secondary.opacity(0.22) : Color.clear)
                            .overlay(
                                Rectangle()
                                    .stroke(Color.secondary.opacity(0.3), lineWidth: 0.5)
                            )
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 0.5)
        )
    }
}

struct WatchImageBlockView: View {
    let subjectId: String
    let assetId: String
    let alt: String?
    let fontSize: Double
    var loadData: (String, String) -> Data? = { _, _ in nil }
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if failed {
                Label(alt ?? EZL("Изображение недоступно"), systemImage: "photo")
                    .font(.system(size: max(11, fontSize - 2)))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: assetId) {
            guard let data = loadData(subjectId, assetId),
                  let decoded = UIImage(data: data) else {
                failed = true
                return
            }
            image = decoded
            failed = false
        }
    }
}
