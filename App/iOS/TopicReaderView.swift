import SwiftUI
import EZSheetCore
import EZSheetStore

struct TopicReaderView: View {
    @EnvironmentObject private var model: AppModel
    let subjectId: String
    let topicId: String

    @State private var topic: Topic?
    @State private var loadError: String?
    @State private var showSettings = false
    @State private var showEdit = false
    @State private var showBlockEditor = false
    @State private var footnoteText: String?

    var body: some View {
        Group {
            if let topic {
                reader(topic)
            } else if let loadError {
                ContentUnavailableView("Не удалось открыть вопрос", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else {
                ProgressView()
            }
        }
        .navigationTitle(topic.map { $0.shortTitle } ?? EZL("Вопрос"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Label("Настройки чтения", systemImage: "textformat.size")
                }
                if let topic {
                    if topic.isManual {
                        Button {
                            showEdit = true
                        } label: {
                            Label("Редактировать", systemImage: "pencil")
                        }
                    } else {
                        Button {
                            showBlockEditor = true
                        } label: {
                            Label("Редактировать блоки", systemImage: "pencil")
                        }
                    }
                }
            }
        }
        .task(id: "\(topicId)|\(model.dataVersion)") {
            load()
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                ReadingSettingsForm()
                    .navigationTitle("Чтение")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Готово") { showSettings = false }
                        }
                    }
            }
            .preferredColorScheme(model.readingSettings.theme.colorScheme)
        }
        .sheet(isPresented: $showEdit) {
            if let topic, topic.isManual {
                ManualTopicEditorView(subjectId: subjectId, existing: topic)
            }
        }
        .sheet(isPresented: $showBlockEditor) {
            if let topic, !topic.isManual {
                ImportedTopicEditorView(subjectId: subjectId, existing: topic)
            }
        }
    }

    private func load() {
        do {
            topic = try model.store.fetchTopic(id: topicId)
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func reader(_ topic: Topic) -> some View {
        let settings = model.readingSettings
        let size = CGFloat(settings.fontSize)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(topic.title)
                            .font(.system(size: size + 6, weight: .bold))
                        if let metadata = topic.metadata, !metadata.isEmpty {
                            Text(metadata)
                                .font(.system(size: max(11, size - 2)))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if topic.sections.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(topic.sections.enumerated()), id: \.element.id) { index, section in
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            proxy.scrollTo(section.id, anchor: .top)
                                        }
                                    } label: {
                                        Text(section.title.isEmpty ? EZLF("Раздел %ld", Int64(index + 1)) : "\(index + 1). \(shortSectionTitle(section.title))")
                                            .font(.caption)
                                            .lineLimit(1)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Color.accentColor.opacity(0.12))
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    ForEach(Array(topic.sections.enumerated()), id: \.element.id) { index, section in
                        VStack(alignment: .leading, spacing: 10) {
                            if !section.title.isEmpty {
                                Text(section.title)
                                    .font(.system(size: size + 3, weight: .bold))
                                    .padding(.top, index == 0 ? 0 : 8)
                            }
                            BlocksView(
                                blocks: section.blocks,
                                subjectId: subjectId,
                                settings: settings
                            )
                            ForEach(section.children) { child in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(child.title)
                                        .font(.system(size: size + 1, weight: .semibold))
                                        .padding(.top, 4)
                                    BlocksView(
                                        blocks: child.blocks,
                                        subjectId: subjectId,
                                        settings: settings
                                    )
                                }
                            }
                        }
                        .id(section.id)
                    }
                    if topic.sections.isEmpty {
                        Text("В этом вопросе пока нет ответа.")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(settings.opacity)
                .textSelection(.enabled)
            }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "ezsheet-footnote" else { return .systemAction }
                let id = url.pathComponents.last?.removingPercentEncoding ?? ""
                let notes = model.subjectSummary(subjectId)?.subject.footnotes ?? []
                footnoteText = notes.first(where: { $0.id == id })?.text ?? EZL("Текст сноски не найден.")
                return .handled
            })
        }
        .preferredColorScheme(settings.theme.colorScheme)
        .alert(
            "Сноска",
            isPresented: Binding(
                get: { footnoteText != nil },
                set: { if !$0 { footnoteText = nil } }
            )
        ) {
            Button("Закрыть", role: .cancel) { footnoteText = nil }
        } message: {
            Text(footnoteText ?? "")
        }
    }

    private func shortSectionTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let paren = trimmed.firstIndex(of: "(") {
            let prefix = trimmed[..<paren].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty { return prefix }
        }
        return trimmed
    }
}
