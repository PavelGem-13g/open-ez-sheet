import SwiftUI
import UniformTypeIdentifiers
import EZSheetCore
import EZSheetStore
import FormatKit

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var searchText = ""
    @State private var showFileImporter = false
    @State private var showAddSubject = false
    @State private var showSettings = false
    @State private var pendingDelete: SubjectSummary?

    private var importContentTypes: [UTType] {
        var types: [UTType] = [.pdf, .plainText, .rtf, .html]
        for ext in FormatRegistry.supportedExtensions where !ext.contains(".") {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        if let zip = UTType(filenameExtension: "zip") { types.append(zip) }
        var seen = Set<String>()
        return types.filter { seen.insert($0.identifier).inserted }
    }

    private var filteredSubjects: [SubjectSummary] {
        let query = searchText.trimmed.normalizedForSearch()
        guard !query.isEmpty else { return model.subjects }
        return model.subjects.filter { summary in
            summary.subject.title.normalizedForSearch().contains(query) ||
            (summary.subject.subtitle ?? "").normalizedForSearch().contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.subjects.isEmpty {
                    ContentUnavailableView {
                        Label("Библиотека пуста", systemImage: "books.vertical")
                    } description: {
                        Text("Импортируйте документ (DOCX, PDF, TXT, Markdown и др.) или создайте предмет и вопросы вручную. Всё хранится только на устройстве.")
                    } actions: {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Импортировать документ", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("library.import")
                        Button("Создать предмет") { showAddSubject = true }
                    }
                } else {
                    List {
                        if !model.subjects.isEmpty {
                            Section {
                                ForEach(filteredSubjects) { summary in
                                    NavigationLink {
                                        SubjectView(subjectId: summary.subject.id)
                                    } label: {
                                        SubjectRow(summary: summary)
                                    }
                                    .accessibilityIdentifier("library.subject")
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            pendingDelete = summary
                                        } label: {
                                            Label("Удалить", systemImage: "trash")
                                        }
                                    }
                                }
                                if filteredSubjects.isEmpty {
                                    Text("Ничего не найдено.")
                                        .foregroundStyle(.secondary)
                                }
                            } header: {
                                if let message = model.lastSyncMessage {
                                    Text(message)
                                        .font(.caption)
                                        .textCase(nil)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .searchable(text: $searchText, prompt: "Поиск предметов")
                    .refreshable { model.refresh() }
                }
            }
            .navigationTitle("OpenEZSheet")
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        model.syncAll()
                    } label: {
                        if model.isSyncingAll {
                            ProgressView()
                        } else {
                            Label("Синхронизировать всё", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(model.isSyncingAll || model.subjects.isEmpty)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showAddSubject = true
                    } label: {
                        Label("Добавить", systemImage: "plus")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Импортировать документ", systemImage: "doc.badge.plus")
                    }
                    .accessibilityIdentifier("library.import")
                    Button {
                        showSettings = true
                    } label: {
                        Label("Настройки", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("library.settings")
                }
            }
            .sheet(isPresented: $showAddSubject) {
                AddSubjectView()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $model.showImportFlow, onDismiss: {
                model.dismissImportFlow()
            }) {
                ImportFlowView()
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: importContentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        model.beginImport(url: url)
                    }
                case .failure(let error):
                    model.lastError = EZLF("Не удалось выбрать файл: %@", error.localizedDescription)
                }
            }
            .confirmationDialog(
                "Удалить предмет?",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Удалить", role: .destructive) {
                    if let summary = pendingDelete {
                        model.deleteSubject(id: summary.subject.id)
                    }
                    pendingDelete = nil
                }
                Button("Отмена", role: .cancel) { pendingDelete = nil }
            } message: {
                Text(EZLF("Вопросы и вложенные изображения предмета «%@» будут удалены без возможности восстановления.", pendingDelete?.subject.title ?? ""))
            }
            .task {
                model.refresh()
                model.importPendingFromSharedContainerIfNeeded()
                model.syncPendingIfPossible()
            }
            .modelErrorAlert()
        }
    }
}

struct SubjectRow: View {
    let summary: SubjectSummary

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(hex: summary.subject.colorHex))
                .frame(width: 6, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.subject.title)
                    .font(.headline)
                    .lineLimit(2)
                if let subtitle = summary.subject.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    Text(RussianPlural.topics(summary.topicCount))
                    Text("·")
                    Text(Formatting.dateTime(summary.subject.updatedAt))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                SyncStatusBadge(sync: summary.sync)
            }
        }
        .padding(.vertical, 4)
    }
}

struct SyncStatusBadge: View {
    let sync: WatchSyncState

    private var color: Color {
        switch sync.status {
        case .synced: return sync.remoteRevision ?? 0 > sync.watchRevision ?? 0 ? .orange : .green
        case .pending: return .orange
        case .error: return .red
        case .notSynced: return .secondary
        }
    }

    private var icon: String {
        switch sync.status {
        case .synced: return "applewatch.radiowaves.left.and.right"
        case .pending: return "clock.arrow.circlepath"
        case .error: return "exclamationmark.triangle"
        case .notSynced: return "applewatch"
        }
    }

    var body: some View {
        Label(sync.status.title, systemImage: icon)
            .font(.caption2)
            .foregroundStyle(color)
    }
}
