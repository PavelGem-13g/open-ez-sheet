import SwiftUI
import EZSheetCore
import EZSheetStore

struct ReadingSettingsSections: View {
    @EnvironmentObject private var model: AppModel

    private var fontSizeBinding: Binding<Double> {
        Binding(
            get: { model.readingSettings.fontSize },
            set: { value in
                var settings = model.readingSettings
                settings.setFontSizeStep(Int(value.rounded()))
                model.updateSettings(settings)
            }
        )
    }

    private var opacityPercentBinding: Binding<Double> {
        Binding(
            get: { model.readingSettings.opacity * 100 },
            set: { value in
                var settings = model.readingSettings
                settings.opacity = value / 100
                model.updateSettings(settings)
            }
        )
    }

    private var themeBinding: Binding<ReaderTheme> {
        Binding(
            get: { model.readingSettings.theme },
            set: { value in
                var settings = model.readingSettings
                settings.theme = value
                model.updateSettings(settings)
            }
        )
    }

    var body: some View {
        Group {
            Section("Размер текста") {
                HStack {
                    Text("11 pt")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: fontSizeBinding, in: 11...22, step: 1)
                        .accessibilityIdentifier("settings.fontSize")
                    Text("22 pt")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(EZLF("Текущий размер: %ld pt", Int64(model.readingSettings.fontSize.rounded())))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.fontSizeValue")
            }
            Section("Прозрачность и предпросмотр") {
                HStack {
                    Text("30%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: opacityPercentBinding, in: 30...100, step: 5)
                        .accessibilityIdentifier("settings.opacity")
                    Text("100%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(EZLF("Текущая прозрачность: %ld%%", Int64(model.readingSettings.opacityPercent)))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.opacityValue")
                if model.readingSettings.hasLowContrastWarning {
                    Label("Низкий контраст: значения ниже 50% могут затруднять чтение.", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Пример текста ответа и inline-кода")
                        .font(.system(size: model.readingSettings.fontSize))
                    Text("int main() { return 0; }")
                        .font(.system(size: max(11, model.readingSettings.fontSize - 1), design: .monospaced))
                }
                .opacity(model.readingSettings.opacity)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Section("Тема") {
                Picker("Оформление", selection: themeBinding) {
                    ForEach(ReaderTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }
}

struct ReadingSettingsForm: View {
    var body: some View {
        Form {
            ReadingSettingsSections()
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var storage: StorageSummary?

    var body: some View {
        NavigationStack {
            Form {
                Section("Чтение") {
                    Text("Настройки применяются сразу и сохраняются на этом устройстве отдельно от Apple Watch.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ReadingSettingsSections()
                Section("Хранилище") {
                    if let storage {
                        LabeledContent("Предметы", value: "\(storage.subjectCount)")
                        LabeledContent("Вопросы", value: "\(storage.topicCount)")
                        LabeledContent("Изображения", value: "\(storage.assetCount)")
                        LabeledContent("Занято", value: Formatting.bytes(storage.totalBytes))
                    } else {
                        ProgressView()
                    }
                }
                Section("О приложении") {
                    LabeledContent("Версия парсера", value: ParserInfo.version)
                    LabeledContent("Версия схемы", value: "\(ParserInfo.schemaVersion)")
                    LabeledContent("Приватность", value: "Data Not Collected")
                    Text("Документы обрабатываются и хранятся только на устройстве. Сетевых запросов, аккаунтов и аналитики нет.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Приложение предназначено для учебных заметок и подготовки к экзаменам.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Диагностика") {
                    NavigationLink {
                        LogView()
                    } label: {
                        Label(EZLF("Локальный журнал (%ld)", Int64(model.logs.count)), systemImage: "list.bullet.rectangle")
                    }
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
            .preferredColorScheme(model.readingSettings.theme.colorScheme)
            .task {
                storage = try? model.store.storageSummary()
            }
        }
    }
}

struct LogView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            if model.logs.isEmpty {
                ContentUnavailableView("Журнал пуст", systemImage: "list.bullet.rectangle")
            } else {
                ForEach(Array(model.logs.reversed().enumerated()), id: \.offset) { _, entry in
                    Text(entry)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Журнал")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: model.logs.joined(separator: "\n")) {
                    Label("Экспорт", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    model.clearLogs()
                } label: {
                    Label("Очистить", systemImage: "trash")
                }
                .disabled(model.logs.isEmpty)
            }
        }
    }
}
