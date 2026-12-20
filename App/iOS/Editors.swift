import SwiftUI
import EZSheetCore
import EZSheetStore

struct AddSubjectView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var subtitle = ""
    @State private var colorHex = SubjectPalette.colors[0]

    var body: some View {
        NavigationStack {
            Form {
                Section("Предмет") {
                    TextField("Название", text: $title)
                    TextField("Подзаголовок (необязательно)", text: $subtitle)
                }
                Section("Цвет") {
                    HStack(spacing: 14) {
                        ForEach(SubjectPalette.colors, id: \.self) { hex in
                            Button {
                                colorHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 30, height: 30)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.primary, lineWidth: colorHex == hex ? 2 : 0)
                                            .padding(2)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(EZLF("Цвет %@", hex))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Новый предмет")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Создать") {
                        model.createSubject(title: title, subtitle: subtitle, colorHex: colorHex)
                        dismiss()
                    }
                    .disabled(title.trimmed.isEmpty)
                }
            }
        }
    }
}

struct SubjectMetaEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let subject: Subject
    @State private var title: String
    @State private var subtitle: String
    @State private var colorHex: String

    init(subject: Subject) {
        self.subject = subject
        _title = State(initialValue: subject.title)
        _subtitle = State(initialValue: subject.subtitle ?? "")
        _colorHex = State(initialValue: subject.colorHex)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Предмет") {
                    TextField("Название", text: $title)
                    TextField("Подзаголовок", text: $subtitle)
                }
                Section("Цвет") {
                    HStack(spacing: 14) {
                        ForEach(SubjectPalette.colors, id: \.self) { hex in
                            Button {
                                colorHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 30, height: 30)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.primary, lineWidth: colorHex == hex ? 2 : 0)
                                            .padding(2)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Изменить предмет")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        model.updateSubjectMeta(
                            id: subject.id,
                            title: title,
                            subtitle: subtitle,
                            colorHex: colorHex
                        )
                        dismiss()
                    }
                    .disabled(title.trimmed.isEmpty)
                }
            }
        }
    }
}

struct AddManualTopicView: View {
    let subjectId: String
    var body: some View {
        ManualTopicEditorView(subjectId: subjectId, existing: nil)
    }
}

struct ManualTopicEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let subjectId: String
    let existing: Topic?
    @State private var title: String
    @State private var answer: String
    @State private var validationMessage: String?

    init(subjectId: String, existing: Topic?) {
        self.subjectId = subjectId
        self.existing = existing
        _title = State(initialValue: existing?.title ?? "")
        let existingText: String
        if let existing {
            let blocks = existing.sections.flatMap { $0.allBlocks() }
            existingText = blocks.compactMap { block -> String? in
                if case .paragraph(let spans) = block { return spans.plainText }
                return block.plainText
            }.joined(separator: "\n")
        } else {
            existingText = ""
        }
        _answer = State(initialValue: existingText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Вопрос") {
                    TextField("Название вопроса", text: $title)
                }
                Section("Ответ") {
                    TextEditor(text: $answer)
                        .frame(minHeight: 180)
                }
                if let validationMessage {
                    Section {
                        Text(validationMessage)
                            .foregroundStyle(.red)
                    }
                }
                if existing != nil {
                    Section {
                        Text("Импортированные вопросы доступны только для чтения. Здесь редактируется вручную созданный вопрос.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(existing == nil ? EZL("Новый вопрос") : EZL("Редактирование"))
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
        let success: Bool
        if let existing {
            success = model.updateManualTopic(id: existing.id, subjectId: subjectId, title: title, answer: answer)
        } else {
            success = model.addManualTopic(subjectId: subjectId, title: title, answer: answer)
        }
        if success {
            dismiss()
        } else {
            validationMessage = model.lastError
            model.lastError = nil
        }
    }
}
