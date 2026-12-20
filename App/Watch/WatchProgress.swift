import Foundation

/// Local-only reading progress and bookmarks on the watch.
enum WatchProgress {
    private static let defaults = UserDefaults.standard

    private static func lastTopicKey(_ subjectId: String) -> String {
        "openezsheet.watch.lastTopic.v1.\(subjectId)"
    }

    private static func lastSectionKey(_ topicId: String) -> String {
        "openezsheet.watch.lastSection.v1.\(topicId)"
    }

    private static func bookmarksKey(_ subjectId: String) -> String {
        "openezsheet.watch.bookmarks.v1.\(subjectId)"
    }

    static func lastTopic(subjectId: String) -> String? {
        defaults.string(forKey: lastTopicKey(subjectId))
    }

    static func setLastTopic(_ topicId: String, subjectId: String) {
        defaults.set(topicId, forKey: lastTopicKey(subjectId))
    }

    static func lastSection(topicId: String) -> String? {
        defaults.string(forKey: lastSectionKey(topicId))
    }

    static func setLastSection(_ sectionId: String, topicId: String) {
        defaults.set(sectionId, forKey: lastSectionKey(topicId))
    }

    static func bookmarks(subjectId: String) -> Set<String> {
        Set(defaults.stringArray(forKey: bookmarksKey(subjectId)) ?? [])
    }

    static func isBookmarked(topicId: String, subjectId: String) -> Bool {
        bookmarks(subjectId: subjectId).contains(topicId)
    }

    @discardableResult
    static func toggleBookmark(topicId: String, subjectId: String) -> Bool {
        var set = bookmarks(subjectId: subjectId)
        let added: Bool
        if set.contains(topicId) {
            set.remove(topicId)
            added = false
        } else {
            set.insert(topicId)
            added = true
        }
        defaults.set(Array(set).sorted(), forKey: bookmarksKey(subjectId))
        return added
    }
}
