import SwiftUI
import EZSheetCore
import EZSheetStore

struct ImportFlowView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pdfPassword = ""

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .idle:
                    ProgressView("Подготовка…")
                case .working(let message):
                    workingView(message)
                case .preview(let preview):
                    previewView(preview)
                case .success(let info):
                    successView(info)
                case .error(let error):
                    errorView(error)
                }
            }
            .navigationTitle("Импорт документа")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    switch model.phase {
                    case .success:
                        Button("Готово") { model.finishImportFlow() }
                    default:
                        Button("Отмена") { model.cancelImport() }
                    }
                }
            }
        }
        .interactiveDismissDisabled({ () -> Bool in
            switch model.phase {
            case .success, .error, .idle: return false
            default: return true
            }
        }())
    }

    private func workingView(_ message: String) -> some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)
            Text(message)
                .font(.headline)
            Text("Документ обрабатывается локально, без сети и без отправки на сервер.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Отменить импорт", role: .destructive) {
                model.cancelImport()
            }
            .buttonStyle(.bordered)
        }
        .padding(32)
    }

    private func previewView(_ preview: ImportPreview) -> some View {
        let result = preview.result
        let doc = result.document
        let warnings = result.diagnostics.filter { $0.severity != .info }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(doc.title)
                            .font(.title2.bold())
                            .accessibilityIdentifier("import.previewTitle")
                        if let subtitle = doc.subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let descriptor = preview.descriptor {
                            HStack(spacing: 6) {
                                Text(descriptor.displayName)
                                    .font(.caption.weight(.semibold))
                                Text("·")
                                Text(EZL(descriptor.supportLevel.title))
                                    .font(.caption)
                            }
                            .foregroundStyle(.secondary)
                            Text(EZL(descriptor.limitations))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(Formatting.statsLine(result.stats))
                            .font(.callout.weight(.medium))
                            .padding(.top, 4)
                            .accessibilityIdentifier("import.previewStats")
                        Text(EZLF("Разделов: %ld · подразделов: %ld · строк таблиц: %ld", Int64(result.stats.sectionCount), Int64(result.stats.subsectionCount), Int64(result.stats.tableRowCount)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.accentColor.opacity(0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Название предмета")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(
                            doc.title,
                            text: Binding(
                                get: {
                                    if case .preview(let current) = model.phase { return current.titleOverride }
                                    return ""
                                },
                                set: { model.setPreviewTitleOverride($0) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        Toggle(
                            "Считать заголовки H1 темами",
                            isOn: Binding(
                                get: {
                                    if case .preview(let current) = model.phase { return current.h1AsTopics }
                                    return preview.h1AsTopics
                                },
                                set: { model.setH1AsTopics($0) }
                            )
                        )
                        .font(.footnote)
                    }
                    .padding(14)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    if !warnings.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(EZLF("Предупреждения (%ld)", Int64(warnings.count)), systemImage: "exclamationmark.triangle")
                                .font(.headline)
                                .foregroundStyle(.orange)
                            ForEach(warnings) { diagnostic in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(diagnostic.code): \(diagnostic.message)")
                                        .font(.caption)
                                    if let location = diagnostic.location {
                                        Text(location)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.orange.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Структура документа")
                            .font(.headline)
                        Text(doc.title)
                            .font(.subheadline.bold())
                        ForEach(doc.topics) { topic in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(topic.ordinal). \(topic.title)")
                                    .font(.footnote.bold())
                                if let metadata = topic.metadata, !metadata.isEmpty {
                                    Text(metadata)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(topic.sections) { section in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("H2 · \(section.title)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        ForEach(section.children) { child in
                                            Text("H3 · \(child.title)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .padding(.leading, 14)
                                        }
                                    }
                                    .padding(.leading, 12)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            Divider()
            actionBar(preview)
        }
    }

    private func actionBar(_ preview: ImportPreview) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                if preview.matches.isEmpty {
                    Button {
                        model.confirmImport(choice: .copy)
                    } label: {
                        Label("Импортировать", systemImage: "tray.and.arrow.down.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("import.confirm")
                } else {
                    Text("Найдено совпадение. Выберите действие:")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(preview.matches, id: \.subjectId) { match in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.subjectTitle)
                                .font(.subheadline.weight(.semibold))
                            Text(EZL(match.showsExactHashMatch ? "Совпадает SHA-256 исходного файла" : "Совпадает имя файла"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(EZLF("Последний импорт: %@", Formatting.dateTime(match.lastImportedAt)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Button {
                                model.confirmImport(choice: .replace(match.subjectId))
                            } label: {
                                Label("Заменить", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("import.replace")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.secondary.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    Button {
                        model.confirmImport(choice: .copy)
                    } label: {
                        Label("Создать копию", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("import.copy")
                    Button("Отмена", role: .cancel) {
                        model.cancelImport()
                    }
                    .accessibilityIdentifier("import.cancel")
                }
            }
            .padding()
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: preview.matches.isEmpty ? 90 : 330)
    }

    private func successView(_ info: ImportSuccessInfo) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 54))
                .foregroundStyle(.green)
            Text(info.title)
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("import.successTitle")
            Text(Formatting.statsLine(info.stats))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("import.successStats")
            Text("Документ сохранён локально. Передача на Apple Watch запускается автоматически при доступности часов или по кнопке «Синхронизировать».")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Готово") { model.finishImportFlow() }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("import.done")
        }
        .padding(28)
    }

    private func errorView(_ info: ImportErrorInfo) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.red)
            Text(EZL(info.cancelled ? "Импорт отменён" : "Не удалось импортировать файл"))
                .font(.title3.bold())
            Text(EZLF("Код: %@", info.code))
                .font(.caption.monospaced())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
            Text(info.message)
                .font(.body)
                .multilineTextAlignment(.center)
            if info.code == "pdf_password_required" || info.code == "pdf_wrong_password" {
                SecureField("Пароль PDF", text: $pdfPassword)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.password)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
                    .accessibilityIdentifier("import.pdfPassword")
                Button("Открыть PDF") {
                    let password = pdfPassword
                    pdfPassword = ""
                    model.retryPDFImport(password: password)
                }
                .buttonStyle(.borderedProminent)
                .disabled(pdfPassword.isEmpty)
                .accessibilityIdentifier("import.pdfUnlock")
            } else if info.code == "pdf_permissions_restricted" {
                Button("Продолжить импорт") { model.confirmRestrictedPDFImport() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("import.pdfConfirmPermissions")
            }
            Text("Библиотека не изменена.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                if !info.cancelled && info.code != "pdf_password_required" && info.code != "pdf_wrong_password" && info.code != "pdf_permissions_restricted" {
                    Button("Повторить") { model.retryLastImport() }
                        .buttonStyle(.bordered)
                }
                Button("Закрыть") { model.dismissImportFlow() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(28)
    }
}
