import Foundation
import EZSheetCore

public struct DocxParser: Sendable {
    public init() {}

    public func parse(url: URL, options: ParseOptions = .default) async throws -> ParseResult {
        try Task.checkCancellation()
        return try InternalDocxParser(options: options).parse(url: url)
    }
}

final class InternalDocxParser {
    private let options: ParseOptions
    private let diagnostics = DiagnosticBag()

    init(options: ParseOptions) {
        self.options = options
    }

    func parse(url: URL) throws -> ParseResult {
        if Task.isCancelled { throw ParserError.cancelled }
        let sourceData: Data
        do {
            sourceData = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw ParserError.invalidZip
        }
        if sourceData.isEmpty { throw ParserError.emptyFile }
        if sourceData.count > options.maxCompressedBytes {
            throw ParserError.limitExceeded("сжатый размер файла")
        }
        let sourceHash = sourceData.sha256Hex

        let archive = try DocxArchive(url: url, options: options)
        let mainPart = try archive.mainDocumentPath()
        try archive.validateContentTypes(mainPart: mainPart)
        let documentRoot = try archive.xml(for: mainPart)
        guard let body = documentRoot.child("body") else {
            throw ParserError.xmlMalformed("\(mainPart): отсутствует w:body")
        }

        let relationships = try archive.relationships(for: mainPart)

        let stylesRoot: XMLNode?
        if let stylesPath = try relatedPartPath(archive: archive, part: mainPart, relationships: relationships, typeSuffix: "/styles", fallback: "word/styles.xml") {
            stylesRoot = try archive.xml(for: stylesPath)
        } else {
            stylesRoot = nil
        }
        let numberingRoot: XMLNode?
        if let numberingPath = try relatedPartPath(archive: archive, part: mainPart, relationships: relationships, typeSuffix: "/numbering", fallback: "word/numbering.xml") {
            numberingRoot = try archive.xml(for: numberingPath)
        } else {
            numberingRoot = nil
        }

        let footnoteTexts = try loadNotes(archive: archive, part: mainPart, relationships: relationships, typeSuffix: "/footnotes", fallback: "word/footnotes.xml", elementName: "footnote")
        let endnoteTexts = try loadNotes(archive: archive, part: mainPart, relationships: relationships, typeSuffix: "/endnotes", fallback: "word/endnotes.xml", elementName: "endnote")

        let styles = DocxStyles(root: stylesRoot)
        for cycle in styles.cycles {
            diagnostics.add("style_cycle", severity: .warning, message: "Обнаружен цикл в цепочке стилей: \(cycle).", location: "styles.xml")
        }
        let numbering = DocxNumbering(root: numberingRoot)
        let media = DocxMedia(
            archive: archive,
            documentPart: mainPart,
            relationships: relationships,
            options: options,
            diagnostics: diagnostics
        )
        let footnoteContext = FootnoteContext(footnotes: footnoteTexts, endnotes: endnoteTexts)
        let bodyParser = BodyParser(
            styles: styles,
            numbering: numbering,
            relationships: relationships,
            media: media,
            footnotes: footnoteContext,
            diagnostics: diagnostics,
            options: options
        )
        let items = try bodyParser.parseBody(body)
        let structure = StructureBuilder.build(
            items: items,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            diagnostics: diagnostics,
            h1AsTopics: options.h1AsTopics
        )
        let finalDiagnostics = diagnostics.items
        let document = NormalizedDocument(
            schemaVersion: ParserInfo.schemaVersion,
            title: structure.title,
            subtitle: structure.subtitle,
            frontMatter: structure.frontMatter,
            topics: structure.topics,
            assets: media.assetsByID.values.sorted { $0.id < $1.id },
            diagnostics: finalDiagnostics,
            footnotes: footnoteContext.resolvedFootnotes()
        )
        let stats = StatsCalculator.compute(
            topics: structure.topics,
            frontMatter: structure.frontMatter,
            inlineCodeRunCount: bodyParser.inlineCodeRunCount,
            tocEntryCount: structure.tocEntryCount,
            pageBreakCount: bodyParser.pageBreakCount,
            diagnostics: finalDiagnostics
        )
        return ParseResult(
            document: document,
            diagnostics: finalDiagnostics,
            stats: stats,
            sourceSHA256: sourceHash,
            assetData: media.assetData
        )
    }

    private func relatedPartPath(
        archive: DocxArchive,
        part: String,
        relationships: [String: Relationship],
        typeSuffix: String,
        fallback: String
    ) throws -> String? {
        for rel in relationships.values where rel.type.hasSuffix(typeSuffix) && !rel.isExternal {
            if let target = DocxArchive.resolveTarget(basePart: part, target: rel.target), archive.contains(target) {
                return target
            }
        }
        if archive.contains(fallback) { return fallback }
        return nil
    }

    private func loadNotes(
        archive: DocxArchive,
        part: String,
        relationships: [String: Relationship],
        typeSuffix: String,
        fallback: String,
        elementName: String
    ) throws -> [String: String] {
        guard let path = try relatedPartPath(archive: archive, part: part, relationships: relationships, typeSuffix: typeSuffix, fallback: fallback) else {
            return [:]
        }
        let root = try archive.xml(for: path)
        var result: [String: String] = [:]
        for note in root.childrenNamed(elementName) {
            guard let id = note.attr("id") else { continue }
            let type = note.attr("type")?.lowercased()
            if type == "separator" || type == "continuationseparator" || type == "continuationnotice" { continue }
            let text = note.descendants("t").map(\.stringValue).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result[id] = text }
        }
        return result
    }
}
