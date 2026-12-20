import SwiftUI
import EZSheetCore
import EZSheetStore

struct WatchReaderView: View {
    @EnvironmentObject private var model: WatchAppModel
    let subjectId: String
    let topicId: String

    @State private var topic: Topic?
    @State private var selectedSectionId: String?
    @State private var loadError: String?
    @State private var activeFootnote: Footnote?
    @State private var isBookmarked = false
    @State private var topics: [TopicSummary] = []

    private var isStale: Bool {
        guard let summary = model.subjectSummary(subjectId) else { return false }
        return summary.isStaleOnWatch || summary.sync.status == .pending
    }

    private var currentIndex: Int? {
        topics.firstIndex { $0.id == topicId }
    }

    private var previousTopic: TopicSummary? {
        guard let index = currentIndex, index > 0 else { return nil }
        return topics[index - 1]
    }

    private var nextTopic: TopicSummary? {
        guard let index = currentIndex, index + 1 < topics.count else { return nil }
        return topics[index + 1]
    }

    private var footnotes: [Footnote] {
        model.subjectSummary(subjectId)?.subject.footnotes ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if isStale {
                    WatchStaleBadge()
                }
                if let topic {
                    reader(topic)
                    navigationFooter
                } else if let loadError {
                    Text(loadError)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal, 2)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "ezsheet-footnote" else { return .systemAction }
            let id = url.pathComponents.last?.removingPercentEncoding ?? ""
            if let note = footnotes.first(where: { $0.id == id }) {
                activeFootnote = note
            } else {
                activeFootnote = Footnote(id: id, text: EZL("Текст сноски не найден."))
            }
            return .handled
        })
        .navigationTitle(topic.map { $0.shortTitle } ?? EZL("Вопрос"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $activeFootnote) { note in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Сноска")
                        .font(.headline)
                    Text(note.text)
                        .font(.system(size: CGFloat(model.readingSettings.fontSize)))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
            }
        }
        .task(id: "\(topicId)|\(model.dataVersion)") {
            load()
        }
    }

    @ViewBuilder
    private func reader(_ topic: Topic) -> some View {
        WatchReaderContent(
            topic: topic,
            subjectId: subjectId,
            selectedSection: selectedSection(topic) ?? topic.sections.first,
            settings: model.readingSettings,
            isBookmarked: isBookmarked,
            onToggleBookmark: {
                isBookmarked = WatchProgress.toggleBookmark(topicId: topicId, subjectId: subjectId)
            },
            onSelectSection: { section in
                selectedSectionId = section.id
                WatchProgress.setLastSection(section.id, topicId: topicId)
            },
            imageDataLoader: { subjectId, assetId in
                try? model.store.assetData(subjectId: subjectId, assetId: assetId)
            }
        )
    }

    @ViewBuilder
    private var navigationFooter: some View {
        if previousTopic != nil || nextTopic != nil {
            HStack(spacing: 6) {
                if let previousTopic {
                    NavigationLink {
                        WatchReaderView(subjectId: subjectId, topicId: previousTopic.id)
                    } label: {
                        Label("Пред.", systemImage: "chevron.left")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Предыдущий вопрос")
                    .accessibilityIdentifier("watch.reader.previous")
                }
                if let nextTopic {
                    NavigationLink {
                        WatchReaderView(subjectId: subjectId, topicId: nextTopic.id)
                    } label: {
                        Label("След.", systemImage: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Следующий вопрос")
                    .accessibilityIdentifier("watch.reader.next")
                }
            }
            .padding(.top, 4)
        }
    }

    private func selectedSection(_ topic: Topic) -> SectionNode? {
        guard let id = selectedSectionId else { return nil }
        return topic.sections.first { $0.id == id }
    }

    private func load() {
        do {
            let fetched = try model.store.fetchTopic(id: topicId)
            topic = fetched
            if let current = selectedSectionId, fetched.sections.contains(where: { $0.id == current }) {
                // Keep the section selected by the user.
            } else if let saved = WatchProgress.lastSection(topicId: topicId),
                      fetched.sections.contains(where: { $0.id == saved }) {
                selectedSectionId = saved
            } else {
                selectedSectionId = fetched.sections.first?.id
            }
            WatchProgress.setLastTopic(topicId, subjectId: subjectId)
            if let selectedSectionId {
                WatchProgress.setLastSection(selectedSectionId, topicId: topicId)
            }
            isBookmarked = WatchProgress.isBookmarked(topicId: topicId, subjectId: subjectId)
            topics = (try? model.store.listTopics(subjectId: subjectId)) ?? []
            loadError = nil
        } catch {
            loadError = EZL("Не удалось открыть вопрос.")
        }
    }
}
