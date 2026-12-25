import Foundation
import EZSheetCore

struct EPUBParser {
    private struct ManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: String
        let path: String?
    }

    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let archive: FormatZipArchive
        do {
            archive = try FormatZipArchive(url: url, options: options)
        } catch let error as ParserError {
            switch error {
            case .macroEnabled, .encrypted, .limitExceeded, .emptyFile:
                throw error
            default:
                throw ParserError.notEPUB
            }
        }
        let lowerPaths = archive.paths.map { $0.lowercased() }
        if lowerPaths.contains("meta-inf/encryption.xml") || lowerPaths.contains("meta-inf/rights.xml") {
            throw ParserError.epubDRMProtected
        }
        if lowerPaths.contains(where: { $0.hasPrefix("meta-inf/") && $0.hasSuffix("rights.xml") }) {
            throw ParserError.epubDRMProtected
        }
        guard archive.contains("mimetype"),
              let mimetype = try? archive.text(for: "mimetype", maxBytes: 256).trimmed,
              mimetype == "application/epub+zip" else {
            throw ParserError.notEPUB
        }
        guard archive.contains("META-INF/container.xml") else { throw ParserError.notEPUB }
        let diagnostics = FormatDiagnosticBag()
        let containerData = try archive.data(for: "META-INF/container.xml", maxBytes: options.maxXMLBytes)
        let containerRoot = try FormatXMLParser.parse(data: containerData, partName: "META-INF/container.xml", maxBytes: options.maxXMLBytes, maxDepth: options.maxXMLDepth)
        guard let rootfile = containerRoot.descendants("rootfile").first,
              let fullPathRaw = rootfile.attr("full-path"),
              let opfPath = FormatZipArchive.normalizePath(fullPathRaw),
              archive.contains(opfPath) else {
            throw ParserError.notEPUB
        }

        let opfData = try archive.data(for: opfPath, maxBytes: options.maxXMLBytes)
        let opfRoot = try FormatXMLParser.parse(data: opfData, partName: opfPath, maxBytes: options.maxXMLBytes, maxDepth: options.maxXMLDepth)
        let metadata = opfRoot.firstDescendant("metadata")
        let title = metadata?.descendants("title").first?.trimmedText
        let creators = metadata?.descendants("creator").map(\.trimmedText).filter { !$0.isEmpty } ?? []
        let language = metadata?.descendants("language").first?.trimmedText
        let publisher = metadata?.descendants("publisher").first?.trimmedText
        let date = metadata?.descendants("date").first?.trimmedText

        guard let manifestNode = opfRoot.firstDescendant("manifest"),
              let spineNode = opfRoot.firstDescendant("spine") else {
            throw ParserError.notEPUB
        }
        var manifest: [String: ManifestItem] = [:]
        var ignoredResources = 0
        for item in manifestNode.childrenNamed("item") {
            guard let id = item.attr("id"), let href = item.attr("href") else { continue }
            let mediaType = (item.attr("media-type") ?? "").lowercased()
            let properties = item.attr("properties") ?? ""
            let resolved = FormatZipArchive.resolve(base: opfPath, target: href)
            manifest[id] = ManifestItem(id: id, href: href, mediaType: mediaType, properties: properties, path: resolved)
            if !mediaType.isEmpty && mediaType != "application/xhtml+xml" && mediaType != "text/html" && !mediaType.hasPrefix("image/") && mediaType != "application/x-dtbncx+xml" {
                ignoredResources += 1
            }
        }
        if ignoredResources > 0 {
            diagnostics.add(
                "epub_resource_ignored",
                severity: .info,
                message: "Ресурсы EPUB (CSS, шрифты, аудио, видео) не импортируются.",
                location: opfPath
            )
        }

        // Optional navigation document for chapter titles.
        var navTitles: [String: String] = [:]
        if let navItem = manifest.values.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let navPath = navItem.path, archive.contains(navPath),
           let navData = try? archive.data(for: navPath, maxBytes: options.maxXMLBytes),
           let navText = String(data: navData, encoding: .utf8),
           let navRoot = try? HTMLTokenizer.parse(navText, maxDepth: options.maxXMLDepth) {
            collectNavTitles(navRoot, basePath: navPath, into: &navTitles)
        }

        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        var allItems: [ContentItem] = []
        var chaptersProcessed = 0
        var lastFootnoteStore: FormatFootnoteStore?

        for itemref in spineNode.childrenNamed("itemref") {
            if Task.isCancelled { throw ParserError.cancelled }
            if itemref.attr("linear")?.lowercased() == "no" { continue }
            guard let idref = itemref.attr("idref"), let item = manifest[idref] else { continue }
            guard let chapterPath = item.path, archive.contains(chapterPath) else {
                diagnostics.add("md_asset_missing", severity: .warning, message: "Глава EPUB «\(item.href)» не найдена в контейнере.", location: opfPath)
                continue
            }
            let lowerPath = chapterPath.lowercased()
            guard lowerPath.hasSuffix(".xhtml") || lowerPath.hasSuffix(".html") || lowerPath.hasSuffix(".htm") || lowerPath.hasSuffix(".xml") else {
                continue
            }
            chaptersProcessed += 1
            if chaptersProcessed > 2_000 {
                throw ParserError.limitExceeded("число глав EPUB (2 000)")
            }
            let rawData: Data
            do {
                rawData = try archive.data(for: chapterPath, maxBytes: options.maxTextBytes)
            } catch let error as ParserError {
                if case .limitExceeded = error { throw error }
                diagnostics.add("md_asset_missing", severity: .warning, message: "Не удалось прочитать главу EPUB «\(item.href)».", location: chapterPath)
                continue
            }
            let decoded: FormatText.Decoded
            do {
                decoded = try FormatText.decode(data: rawData)
            } catch {
                diagnostics.add("encoding_ambiguous", severity: .warning, message: "Не удалось определить кодировку главы EPUB «\(item.href)».", location: chapterPath)
                continue
            }
            let root: HTMLNode
            do {
                root = try HTMLTokenizer.parse(decoded.text, maxDepth: options.maxXMLDepth)
            } catch {
                diagnostics.add("epub_chapter_corrupted", severity: .warning, message: "Глава EPUB «\(item.href)» повреждена и пропущена.", location: chapterPath)
                continue
            }
            let footnotes = FormatFootnoteStore()
            var footnoteTargets = Set<String>()
            collectFootnotes(in: root, into: footnotes, targets: &footnoteTargets)
            pruneFootnoteBodies(in: root, targets: footnoteTargets)
            let chapterFilePath = chapterPath
            let renderer = HTMLRenderer(
                options: options,
                diagnostics: diagnostics,
                footnotes: footnotes,
                assets: assets,
                imageResolver: { src in
                    guard let resolved = FormatZipArchive.resolve(base: chapterFilePath, target: src) else { return nil }
                    let lower = resolved.lowercased()
                    guard lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".gif") || lower.hasSuffix(".heic") || lower.hasSuffix(".webp") || lower.hasSuffix(".svg") else {
                        return nil
                    }
                    if lower.hasSuffix(".svg") {
                        return nil
                    }
                    guard archive.contains(resolved) else { return nil }
                    guard let data = try? archive.data(for: resolved, maxBytes: options.maxImageBytes) else { return nil }
                    return HTMLImageResource(
                        data: data,
                        mime: FormatText.mimeType(forPath: resolved),
                        fileName: (resolved as NSString).lastPathComponent
                    )
                },
                baseLocation: chapterPath
            )
            var chapterItems = renderer.render(root)
            if chapterItems.isEmpty { continue }
            let hasH1 = chapterItems.contains { item in
                if case .heading(let level, _) = item, level == 1 { return true }
                return false
            }
            if !hasH1 {
                let headingText: String
                if let navTitle = navTitles[normalizeHref(chapterPath, relativeTo: opfPath)] ?? navTitles[chapterPath] {
                    headingText = navTitle
                } else if let docTitle = HTMLRenderer.documentTitle(root), chapterItems.count <= 1 {
                    headingText = docTitle
                } else if let docTitle = HTMLRenderer.documentTitle(root), !docTitle.isEmpty {
                    headingText = docTitle
                } else {
                    headingText = ((item.href as NSString).lastPathComponent as NSString).deletingPathExtension
                }
                var title = headingText.trimmed
                if title.isEmpty { title = "Глава \((chapterItems.isEmpty ? 1 : chaptersProcessed))" }
                chapterItems.insert(.heading(level: 1, text: title), at: 0)
            }
            allItems.append(contentsOf: chapterItems)
            let resolvedFootnotes = footnotes.resolvedFootnotes()
            if !resolvedFootnotes.isEmpty {
                lastFootnoteStore = footnotes
            }
            let chapterText = chapterItems.map(\.plainText).joined(separator: "\n")
            if chapterText.count > options.maxCharacters {
                throw ParserError.limitExceeded("число символов EPUB")
            }
            if allItems.count > options.maxBlocks {
                throw ParserError.limitExceeded("число блоков EPUB")
            }
        }
        _ = lastFootnoteStore
        if chaptersProcessed == 0 || allItems.isEmpty {
            throw ParserError.emptyFile
        }
        let fullText = allItems.map(\.plainText).joined(separator: "\n")
        try checkCharacterAndBlockLimits(text: fullText, items: allItems, options: options)

        let allFootnotes = lastFootnoteStore?.resolvedFootnotes() ?? []
        var subtitleParts: [String] = []
        if !creators.isEmpty { subtitleParts.append(creators.joined(separator: ", ")) }
        if let publisher, !publisher.isEmpty { subtitleParts.append(publisher) }
        if let date, !date.isEmpty { subtitleParts.append(String(date.prefix(10))) }
        var front: [Block] = []
        if let title, !title.isEmpty { front.append(.paragraph([InlineSpan(text: title, bold: true)])) }
        if !subtitleParts.isEmpty { front.append(.paragraph([InlineSpan.plain(subtitleParts.joined(separator: " · "))])) }
        if let language, !language.isEmpty { front.append(.paragraph([InlineSpan.plain("Язык: \(language)")])) }

        let sourceHash = (try? Data(contentsOf: url, options: .mappedIfSafe).sha256Hex) ?? url.lastPathComponent.sha256Hex
        return finalizeImport(
            format: .epub,
            parserVersion: FormatRegistry.descriptor(for: .epub).parserVersion,
            items: allItems,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            explicitTitle: title,
            explicitSubtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · "),
            frontMatterOverride: front.isEmpty ? nil : front,
            footnotes: allFootnotes,
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: sourceHash,
            h1AsTopics: options.h1AsTopics
        )
    }

    private func normalizeHref(_ path: String, relativeTo opfPath: String) -> String {
        guard let slash = opfPath.lastIndex(of: "/") else { return path }
        let dir = String(opfPath[..<slash])
        if path.hasPrefix(dir + "/") {
            return String(path.dropFirst(dir.count + 1))
        }
        return path
    }

    private func collectNavTitles(_ node: HTMLNode, basePath: String, into titles: inout [String: String]) {
        if node.isText { return }
        if node.name == "a", let href = node.attr("href"), !href.isEmpty {
            let text = node.rawText.trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !text.isEmpty {
                if let resolved = FormatZipArchive.resolve(base: basePath, target: href) {
                    titles[resolved] = text
                }
                let stripped = href.split(separator: "#").first.map(String.init) ?? href
                if let resolved = FormatZipArchive.resolve(base: basePath, target: stripped) {
                    titles[resolved] = text
                }
            }
        }
        for child in node.children {
            collectNavTitles(child, basePath: basePath, into: &titles)
        }
    }

    private func collectFootnotes(in node: HTMLNode, into store: FormatFootnoteStore, targets: inout Set<String>) {
        if node.isText { return }
        let epubType = (node.attr("epub:type") ?? node.attr("role") ?? "").lowercased()
        let id = node.attr("id") ?? ""
        let isNote = epubType.contains("footnote") || epubType.contains("endnote") || epubType.contains("rearnote") ||
            ((node.name == "aside" || node.name == "li" || node.name == "div" || node.name == "p") && (id.lowercased().hasPrefix("fn") || id.lowercased().hasPrefix("note") || id.lowercased().hasPrefix("footnote")))
        if isNote {
            let text = node.rawText.trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !id.isEmpty, !text.isEmpty {
                store.define(id, text: text)
                targets.insert(id)
            }
        }
        for child in node.children {
            collectFootnotes(in: child, into: store, targets: &targets)
        }
    }

    private func pruneFootnoteBodies(in node: HTMLNode, targets: Set<String>) {
        guard !targets.isEmpty else { return }
        node.children.removeAll { child in
            if child.isText { return false }
            if let id = child.attr("id"), targets.contains(id) {
                let epubType = (child.attr("epub:type") ?? "").lowercased()
                if epubType.contains("footnote") || epubType.contains("endnote") || epubType.contains("rearnote") ||
                    child.name == "aside" || (child.name == "li" && id.lowercased().hasPrefix("fn")) {
                    return true
                }
            }
            pruneFootnoteBodies(in: child, targets: targets)
            return false
        }
    }
}
