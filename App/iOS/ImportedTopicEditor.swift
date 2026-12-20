import SwiftUI
import EZSheetCore

struct EditableBlockRow: Identifiable {
    let id: String
    let sectionId: String
    let subsectionId: String?
    let sectionTitle: String
    let originalIndex: Int
    var block: Block

    var kindTitle: String {
        switch block {
        case .paragraph: return EZL("Абзац")
        case .list: return EZL("Список")
        case .code: return EZL("Блок кода")
        case .table: return EZL("Таблица")
        case .image: return EZL("Изображение")
        case .equation: return EZL("Формула")
        case .unsupported: return EZL("Неподдерживаемый объект")
        }
    }

    static func rows(from sections: [SectionNode]) -> [EditableBlockRow] {
        var result: [EditableBlockRow] = []
        for section in sections {
            for (index, block) in section.blocks.enumerated() {
                result.append(EditableBlockRow(
                    id: "\(section.id)|main|\(index)",
                    sectionId: section.id,
                    subsectionId: nil,
                    sectionTitle: section.title,
                    originalIndex: index,
                    block: block
                ))
            }
            for child in section.children {
                for (index, block) in child.blocks.enumerated() {
                    result.append(EditableBlockRow(
                        id: "\(section.id)|\(child.id)|\(index)",
                        sectionId: section.id,
                        subsectionId: child.id,
                        sectionTitle: "\(section.title) → \(child.title)",
                        originalIndex: index,
                        block: block
                    ))
                }
            }
        }
        return result
    }
}

struct ImportedTopicEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let subjectId: String
    let existing: Topic

    @State private var title: String
    @State private var rows: [EditableBlockRow]
    @State private var sections: [SectionNode]
    @State private var validationMessage: String?

    init(subjectId: String, existing: Topic) {
        self.subjectId = subjectId
        self.existing = existing
        _title = State(initialValue: existing.title)
        _sections = State(initialValue: existing.sections)
        _rows = State(initialValue: EditableBlockRow.rows(from: existing.sections))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Вопрос") {
                    TextField("Название вопроса", text: $title)
                }
                if rows.isEmpty {
                    Section {
                        Text("В вопросе не осталось блоков.")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach($rows) { $row in
                    Section {
                        BlockEditorRow(row: $row)
                    } header: {
                        Text("\(row.sectionTitle) · \(row.kindTitle)")
                    }
                }
                .onDelete { offsets in
                    rows.remove(atOffsets: offsets)
                }
                if let validationMessage {
                    Section {
                        Text(validationMessage)
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    Text("Изменения импортированных блоков создают новую ревизию предмета и синхронизируются с Apple Watch.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Редактор блоков")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { save() }
                        .disabled(title.trimmed.isEmpty)
                }
            }
        }
    }

    private func save() {
        guard !title.trimmed.isEmpty else {
            validationMessage = EZL("Название вопроса не может быть пустым.")
            return
        }
        let updatedSections = applyingEdits()
        if model.updateTopic(id: existing.id, subjectId: subjectId, title: title, sections: updatedSections) {
            dismiss()
        } else {
            validationMessage = model.lastError
            model.lastError = nil
        }
    }

    private func applyingEdits() -> [SectionNode] {
        var result = sections
        for sectionIndex in result.indices {
            let section = result[sectionIndex]
            let mainRows = rows
                .filter { $0.sectionId == section.id && $0.subsectionId == nil }
                .sorted { $0.originalIndex < $1.originalIndex }
            if !section.blocks.isEmpty || !mainRows.isEmpty {
                result[sectionIndex].blocks = mainRows.map(\.block)
            }
            for childIndex in result[sectionIndex].children.indices {
                let child = result[sectionIndex].children[childIndex]
                let childRows = rows
                    .filter { $0.sectionId == section.id && $0.subsectionId == child.id }
                    .sorted { $0.originalIndex < $1.originalIndex }
                if !child.blocks.isEmpty || !childRows.isEmpty {
                    result[sectionIndex].children[childIndex].blocks = childRows.map(\.block)
                }
            }
        }
        return result
    }
}

struct BlockEditorRow: View {
    @Binding var row: EditableBlockRow

    var body: some View {
        switch row.block {
        case .paragraph:
            TextEditor(text: paragraphBinding)
                .frame(minHeight: 70)
        case .list(let list):
            if list.ordered {
                Text("Нумерованный список")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(list.items.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 6) {
                    Text("\(index + 1).")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 22, alignment: .trailing)
                    TextField("Текст пункта", text: listItemBinding(index: index), axis: .vertical)
                }
            }
        case .code:
            TextEditor(text: codeBinding)
                .font(.system(.footnote, design: .monospaced))
                .frame(minHeight: 100)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        case .table(let table):
            tableEditor(table)
        case .image(let assetId, _, _, _):
            TextField("Alt-текст", text: imageAltBinding)
                .font(.footnote)
            Text(EZLF("Ассет: %@", assetId))
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        case .equation:
            TextField("Линейный текст формулы", text: equationTextBinding)
                .font(.footnote)
            TextField("LaTeX (необязательно)", text: equationLatexBinding)
                .font(.footnote.monospaced())
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        case .unsupported(let kind, _, _):
            Text(EZLF("Тип: %@", kind))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Alt-текст", text: unsupportedAltBinding)
                .font(.footnote)
        }
    }

    @ViewBuilder
    private func tableEditor(_ table: TableBlock) -> some View {
        if let header = table.header {
            VStack(alignment: .leading, spacing: 4) {
                Text("Заголовок")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(header.cells.indices, id: \.self) { index in
                    TextField(EZLF("Ячейка %ld", Int64(index + 1)), text: tableCellBinding(header: true, row: 0, cell: index), axis: .vertical)
                        .font(.footnote)
                }
            }
        }
        ForEach(table.rows.indices, id: \.self) { rowIndex in
            VStack(alignment: .leading, spacing: 4) {
                Text(EZLF("Строка %ld", Int64(rowIndex + 1)))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(table.rows[rowIndex].cells.indices, id: \.self) { cellIndex in
                    TextField(EZLF("Ячейка %ld", Int64(cellIndex + 1)), text: tableCellBinding(header: false, row: rowIndex, cell: cellIndex), axis: .vertical)
                        .font(.footnote)
                }
            }
        }
    }

    private var paragraphBinding: Binding<String> {
        Binding(
            get: {
                if case .paragraph(let spans) = row.block { return spans.plainText }
                return ""
            },
            set: { newValue in
                if case .paragraph(let spans) = row.block, spans.count == 1, var single = spans.first {
                    single.text = newValue
                    row.block = .paragraph([single])
                } else {
                    row.block = .paragraph([InlineSpan(text: newValue)])
                }
            }
        )
    }

    private func listItemBinding(index: Int) -> Binding<String> {
        Binding(
            get: {
                guard case .list(let list) = row.block, list.items.indices.contains(index) else { return "" }
                return list.items[index].spans.plainText
            },
            set: { newValue in
                guard case .list(var list) = row.block, list.items.indices.contains(index) else { return }
                let oldItem = list.items[index]
                if oldItem.spans.count == 1, var span = oldItem.spans.first {
                    span.text = newValue
                    list.items[index].spans = [span]
                } else {
                    list.items[index].spans = [InlineSpan(text: newValue)]
                }
                row.block = .list(list)
            }
        )
    }

    private var codeBinding: Binding<String> {
        Binding(
            get: {
                if case .code(let text, _) = row.block { return text }
                return ""
            },
            set: { newValue in
                if case .code(_, let language) = row.block {
                    row.block = .code(text: newValue, language: language)
                }
            }
        )
    }

    private func tableCellBinding(header: Bool, row rowIndex: Int, cell cellIndex: Int) -> Binding<String> {
        Binding(
            get: {
                guard case .table(let table) = row.block else { return "" }
                let cells = header ? (table.header?.cells ?? []) : (table.rows.indices.contains(rowIndex) ? table.rows[rowIndex].cells : [])
                return cells.indices.contains(cellIndex) ? cells[cellIndex].plainText : ""
            },
            set: { newValue in
                guard case .table(var table) = row.block else { return }
                if header {
                    guard var cells = table.header?.cells, cells.indices.contains(cellIndex) else { return }
                    updateCell(&cells[cellIndex], text: newValue)
                    table.header = TableRow(cells: cells)
                } else {
                    guard table.rows.indices.contains(rowIndex), table.rows[rowIndex].cells.indices.contains(cellIndex) else { return }
                    updateCell(&table.rows[rowIndex].cells[cellIndex], text: newValue)
                }
                row.block = .table(table)
            }
        )
    }

    private func updateCell(_ cell: inout TableCell, text: String) {
        if cell.spans.count == 1, var single = cell.spans.first {
            single.text = text
            cell.spans = [single]
        } else {
            cell.spans = [InlineSpan(text: text)]
        }
    }

    private var imageAltBinding: Binding<String> {
        Binding(
            get: {
                if case .image(_, let alt, _, _) = row.block { return alt ?? "" }
                return ""
            },
            set: { newValue in
                if case .image(let assetId, _, let width, let height) = row.block {
                    row.block = .image(assetId: assetId, alt: newValue.isEmpty ? nil : newValue, width: width, height: height)
                }
            }
        )
    }

    private var equationTextBinding: Binding<String> {
        Binding(
            get: {
                if case .equation(let text, _, _) = row.block { return text }
                return ""
            },
            set: { newValue in
                if case .equation(_, let latex, let assetId) = row.block {
                    row.block = .equation(text: newValue, latex: latex, assetId: assetId)
                }
            }
        )
    }

    private var equationLatexBinding: Binding<String> {
        Binding(
            get: {
                if case .equation(_, let latex, _) = row.block { return latex ?? "" }
                return ""
            },
            set: { newValue in
                if case .equation(let text, _, let assetId) = row.block {
                    row.block = .equation(text: text, latex: newValue.isEmpty ? nil : newValue, assetId: assetId)
                }
            }
        )
    }

    private var unsupportedAltBinding: Binding<String> {
        Binding(
            get: {
                if case .unsupported(_, let altText, _) = row.block { return altText ?? "" }
                return ""
            },
            set: { newValue in
                if case .unsupported(let kind, _, let diagnosticId) = row.block {
                    row.block = .unsupported(kind: kind, altText: newValue.isEmpty ? nil : newValue, diagnosticId: diagnosticId)
                }
            }
        )
    }
}
