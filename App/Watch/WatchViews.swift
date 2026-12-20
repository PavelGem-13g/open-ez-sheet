import SwiftUI
import EZSheetCore
import EZSheetStore

func watchTopicCount(_ count: Int) -> String {
    if EZLocale.isEnglish {
        return EZLF(count == 1 ? "%ld topic" : "%ld topics", Int64(count))
    }
    return EZLF("%ld вопр.", Int64(count))
}

struct WatchSubjectsView: View {
    @EnvironmentObject private var model: WatchAppModel

    var body: some View {
        NavigationStack {
            Group {
                if model.subjects.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "applewatch.radiowaves.left.and.right")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        Text("Нет материалов")
                            .font(.headline)
                        Text("Откройте OpenEZSheet на iPhone и синхронизируйте предметы.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 8)
                } else {
                    List {
                        ForEach(model.subjects) { summary in
                            NavigationLink {
                                WatchTopicsView(subjectId: summary.subject.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(summary.subject.title)
                                        .font(.headline)
                                        .lineLimit(2)
                                    Text(watchTopicCount(summary.topicCount))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if summary.isStaleOnWatch || summary.sync.status == .pending {
                                        WatchStaleBadge()
                                    }
                                }
                            }
                            .accessibilityIdentifier("watch.subject.\(summary.subject.id)")
                        }
                    }
                }
            }
            .navigationTitle("Предметы")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        WatchSettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Настройки чтения")
                    .accessibilityIdentifier("watch.settings")
                }
            }
        }
        .task {
            model.refresh()
        }
    }
}

struct WatchTopicsView: View {
    @EnvironmentObject private var model: WatchAppModel
    let subjectId: String

    @State private var query = ""
    @State private var topics: [TopicSummary] = []
    @State private var bookmarked: Set<String> = []
    @State private var lastTopicId: String?

    private var summary: SubjectSummary? { model.subjectSummary(subjectId) }

    private var continueTopic: TopicSummary? {
        guard query.trimmed.isEmpty, let lastTopicId else { return nil }
        return topics.first { $0.id == lastTopicId }
    }

    var body: some View {
        List {
            if let summary, summary.isStaleOnWatch || summary.sync.status == .pending {
                WatchStaleBadge()
                    .listRowBackground(Color.orange.opacity(0.15))
            }
            if let continueTopic {
                Section("Продолжить") {
                    NavigationLink {
                        WatchReaderView(subjectId: subjectId, topicId: continueTopic.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(EZLF("Вопрос %ld", Int64(continueTopic.ordinal)), systemImage: "bookmark.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            Text(continueTopic.shortTitle)
                                .font(.body)
                                .lineLimit(2)
                        }
                    }
                }
            }
            if topics.isEmpty {
                Text(EZL(query.isEmpty ? "Вопросов нет" : "Ничего не найдено"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(topics) { topic in
                    NavigationLink {
                        WatchReaderView(subjectId: subjectId, topicId: topic.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text("\(topic.ordinal)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if bookmarked.contains(topic.id) {
                                    Image(systemName: "bookmark.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                        .accessibilityLabel("В закладках")
                                }
                            }
                            Text(topic.shortTitle)
                                .font(.body)
                                .lineLimit(2)
                        }
                    }
                    .accessibilityIdentifier("watch.topic.\(topic.id)")
                }
            }
        }
        .navigationTitle(summary?.subject.title ?? EZL("Вопросы"))
        .searchable(text: $query, prompt: "Поиск")
        .onAppear { refreshProgress() }
        .task(id: "\(subjectId)|\(query)|\(model.dataVersion)") {
            loadTopics()
            refreshProgress()
        }
    }

    private func loadTopics() {
        topics = (try? model.store.searchTopics(subjectId: subjectId, query: query)) ?? []
    }

    private func refreshProgress() {
        bookmarked = WatchProgress.bookmarks(subjectId: subjectId)
        lastTopicId = WatchProgress.lastTopic(subjectId: subjectId)
    }
}

struct WatchSettingsView: View {
    @EnvironmentObject private var model: WatchAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Размер текста")
                    .font(.headline)
                HStack {
                    Button {
                        adjustFont(-1)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.readingSettings.fontSize <= ReadingSettings.fontSizeRange.lowerBound)
                    .accessibilityIdentifier("watch.settings.fontMinus")
                    Spacer()
                    Text("\(Int(model.readingSettings.fontSize.rounded())) pt")
                        .font(.body.monospacedDigit().bold())
                        .accessibilityIdentifier("watch.settings.fontValue")
                    Spacer()
                    Button {
                        adjustFont(1)
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.readingSettings.fontSize >= ReadingSettings.fontSizeRange.upperBound)
                    .accessibilityIdentifier("watch.settings.fontPlus")
                }

                Text("Прозрачность")
                    .font(.headline)
                HStack {
                    Button {
                        adjustOpacity(-5)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.readingSettings.opacity <= ReadingSettings.opacityRange.lowerBound + 0.001)
                    .accessibilityIdentifier("watch.settings.opacityMinus")
                    Spacer()
                    Text("\(model.readingSettings.opacityPercent)%")
                        .font(.body.monospacedDigit().bold())
                        .accessibilityIdentifier("watch.settings.opacityValue")
                    Spacer()
                    Button {
                        adjustOpacity(5)
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.readingSettings.opacity >= ReadingSettings.opacityRange.upperBound - 0.001)
                    .accessibilityIdentifier("watch.settings.opacityPlus")
                }
                if model.readingSettings.hasLowContrastWarning {
                    Label("Низкий контраст ниже 50%", systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("watch.settings.lowContrast")
                }

                Text("Тема")
                    .font(.headline)
                Picker("Тема", selection: Binding(
                    get: { model.readingSettings.theme },
                    set: { value in
                        var settings = model.readingSettings
                        settings.theme = value
                        model.updateSettings(settings)
                    }
                )) {
                    ForEach(ReaderTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                .pickerStyle(.navigationLink)

                Text("Предпросмотр")
                    .font(.headline)
                Text("Пример ответа и inline-кода")
                    .font(.system(size: model.readingSettings.fontSize))
                    .opacity(model.readingSettings.opacity)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                Text("Настройки сохраняются на часах и действуют на все разделы.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Чтение")
    }

    private func adjustFont(_ delta: Double) {
        var settings = model.readingSettings
        settings.setFontSizeStep(Int((settings.fontSize + delta).rounded()))
        model.updateSettings(settings)
    }

    private func adjustOpacity(_ deltaPercent: Double) {
        var settings = model.readingSettings
        settings.opacity += deltaPercent / 100
        model.updateSettings(settings)
    }
}
