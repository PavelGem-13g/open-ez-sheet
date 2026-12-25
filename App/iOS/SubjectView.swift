import SwiftUI
import EZSheetCore
import EZSheetStore

struct SubjectView: View {
    @EnvironmentObject private var model: AppModel
    let subjectId: String

    @State private var query = ""
    @State private var topics: [TopicSummary] = []
    @State private var showAddTopic = false
    @State private var showEditSubject = false
    @State private var showDeleteConfirm = false

    private var summary: SubjectSummary? { model.subjectSummary(subjectId) }

    var body: some View {
        Group {
            if let summary {
                List {
                    Section {
                        headerView(summary)
                    }
                    Section {
                        if topics.isEmpty {
                            ContentUnavailableView {
                                Label("Вопросы не найдены", systemImage: "magnifyingglass")
                            } description: {
                                Text(EZL(query.isEmpty ? "Добавьте вопрос вручную или импортируйте документ." : "Попробуйте изменить запрос."))
                            }
                        } else {
                            ForEach(topics) { topic in
                                NavigationLink {
                                    TopicReaderView(subjectId: subjectId, topicId: topic.id)
                                } label: {
                                    TopicRow(topic: topic)
                                }
                            }
                        }
                    } header: {
                        Text(EZLF("Вопросы · %ld", Int64(topics.count)))
                    }
                }
                .listStyle(.insetGrouped)
                .searchable(text: $query, prompt: "Поиск по названиям и тексту")
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            model.syncSubject(subjectId)
                        } label: {
                            if model.syncingSubjectIds.contains(subjectId) {
                                ProgressView()
                            } else {
                                Label("Синхронизировать", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        .disabled(model.syncingSubjectIds.contains(subjectId))
                        Button {
                            showAddTopic = true
                        } label: {
                            Label("Добавить вопрос", systemImage: "plus")
                        }
                        Menu {
                            Button {
                                showEditSubject = true
                            } label: {
                                Label("Переименовать предмет", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label("Удалить предмет", systemImage: "trash")
                            }
                        } label: {
                            Label("Ещё", systemImage: "ellipsis.circle")
                        }
                    }
                }
            } else {
                ContentUnavailableView("Предмет не найден", systemImage: "books.vertical")
            }
        }
        .navigationTitle(summary?.subject.title ?? EZL("Предмет"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(subjectId)|\(query)|\(model.dataVersion)") {
            loadTopics()
        }
        .sheet(isPresented: $showAddTopic) {
            AddManualTopicView(subjectId: subjectId)
        }
        .sheet(isPresented: $showEditSubject) {
            if let summary {
                SubjectMetaEditorView(subject: summary.subject)
            }
        }
        .confirmationDialog("Удалить предмет?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) {
                model.deleteSubject(id: subjectId)
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Все вопросы и ассеты предмета будут удалены.")
        }
        .modelErrorAlert()
    }

    private func loadTopics() {
        do {
            topics = try model.store.searchTopics(subjectId: subjectId, query: query)
        } catch {
            model.lastError = error.localizedDescription
        }
    }

    private func headerView(_ summary: SubjectSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(summary.subject.title)
                .font(.title3.bold())
            if let subtitle = summary.subject.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text(RussianPlural.topics(summary.topicCount))
                Text("·")
                Text(EZLF("обновлён %@", Formatting.dateTime(summary.subject.updatedAt)))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(EZLF("Ревизия %ld", Int64(summary.subject.revision)))
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                SyncStatusBadge(sync: summary.sync)
                if let last = summary.sync.lastSyncedAt {
                    Text("· \(Formatting.dateTime(last))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = summary.sync.lastError, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Button {
                model.syncSubject(subjectId)
            } label: {
                if model.syncingSubjectIds.contains(subjectId) {
                    Label("Синхронизация…", systemImage: "hourglass")
                } else {
                    Label("Синхронизировать с Apple Watch", systemImage: "applewatch.radiowaves.left.and.right")
                }
            }
            .buttonStyle(.bordered)
            .disabled(model.syncingSubjectIds.contains(subjectId))
        }
        .padding(.vertical, 4)
    }
}

struct TopicRow: View {
    let topic: TopicSummary

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(topic.ordinal)")
                .font(.caption.monospacedDigit().bold())
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(topic.shortTitle)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if let metadata = topic.metadata, !metadata.isEmpty {
                    Text(metadata)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if topic.isManual {
                Text("Ручной")
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14))
                    .clipShape(Capsule())
            }
        }
        .padding(.vertical, 2)
    }
}
