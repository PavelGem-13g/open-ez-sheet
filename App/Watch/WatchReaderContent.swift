import SwiftUI
import EZSheetCore

struct WatchStaleBadge: View {
    var body: some View {
        Label("Есть обновление", systemImage: "arrow.down.circle.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
    }
}

/// Pure reader layout shared by the watch reader and snapshot tests.
/// It intentionally has no store or connectivity dependency so a topic can be
/// rendered deterministically for every watch size and theme.
struct WatchReaderContent: View {
    let topic: Topic
    let subjectId: String
    let selectedSection: SectionNode?
    let settings: ReadingSettings
    let isBookmarked: Bool
    let onToggleBookmark: () -> Void
    let onSelectSection: (SectionNode) -> Void
    var imageDataLoader: (String, String) -> Data? = { _, _ in nil }

    private var size: CGFloat { CGFloat(settings.fontSize) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(topic.title)
                    .font(.system(size: size + 2, weight: .bold))
                    .accessibilityIdentifier("watch.reader.title")
                Spacer(minLength: 0)
                Button(action: onToggleBookmark) {
                    Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: max(12, size - 1)))
                        .foregroundStyle(isBookmarked ? Color.orange : Color.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(EZL(isBookmarked ? "Убрать из закладок" : "Добавить в закладки"))
                .accessibilityIdentifier("watch.bookmark")
            }
            if let metadata = topic.metadata, !metadata.isEmpty {
                Text(metadata)
                    .font(.system(size: max(11, size - 2)))
                    .foregroundStyle(.secondary)
            }
            if topic.sections.count > 1 {
                sectionSwitcher
            }
            if let section = selectedSection {
                Text(section.title)
                    .font(.system(size: size + 1, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("watch.section.title")
                VStack(alignment: .leading, spacing: 8) {
                    WatchBlocksView(blocks: section.blocks, subjectId: subjectId, settings: settings, imageDataLoader: imageDataLoader)
                    ForEach(section.children) { child in
                        Text(child.title)
                            .font(.system(size: size, weight: .semibold))
                            .padding(.top, 2)
                        WatchBlocksView(blocks: child.blocks, subjectId: subjectId, settings: settings, imageDataLoader: imageDataLoader)
                    }
                }
                .opacity(settings.opacity)
            } else {
                Text("В вопросе нет разделов.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 2)
    }

    private var sectionSwitcher: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(topic.sections.enumerated()), id: \.element.id) { index, section in
                    let isSelected = (selectedSection?.id ?? topic.sections.first?.id) == section.id
                    Button {
                        onSelectSection(section)
                    } label: {
                        Text("\(index + 1)")
                            .font(.system(size: max(11, size - 3), weight: .semibold))
                            .frame(minWidth: 24, minHeight: 24)
                            .padding(.horizontal, 4)
                            .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.2))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(section.title.isEmpty ? EZLF("Раздел %ld", Int64(index + 1)) : section.title)
                    .accessibilityIdentifier("watch.section.\(index + 1)")
                }
            }
        }
    }
}
