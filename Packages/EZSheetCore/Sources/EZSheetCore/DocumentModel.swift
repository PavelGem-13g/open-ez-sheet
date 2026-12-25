import Foundation
import CryptoKit

public struct NormalizedDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var title: String
    public var subtitle: String?
    public var frontMatter: [Block]
    public var topics: [Topic]
    public var assets: [AssetMeta]
    public var diagnostics: [Diagnostic]
    public var footnotes: [Footnote]

    public init(
        schemaVersion: Int = 1,
        title: String,
        subtitle: String? = nil,
        frontMatter: [Block] = [],
        topics: [Topic] = [],
        assets: [AssetMeta] = [],
        diagnostics: [Diagnostic] = [],
        footnotes: [Footnote] = []
    ) {
        self.schemaVersion = schemaVersion
        self.title = title
        self.subtitle = subtitle
        self.frontMatter = frontMatter
        self.topics = topics
        self.assets = assets
        self.diagnostics = diagnostics
        self.footnotes = footnotes
    }
}

public struct Topic: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var ordinal: Int
    public var title: String
    public var metadata: String?
    public var sections: [SectionNode]
    public var isManual: Bool

    public init(
        id: String,
        ordinal: Int,
        title: String,
        metadata: String? = nil,
        sections: [SectionNode] = [],
        isManual: Bool = false
    ) {
        self.id = id
        self.ordinal = ordinal
        self.title = title
        self.metadata = metadata
        self.sections = sections
        self.isManual = isManual
    }
}

public struct SectionNode: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var level: Int
    public var title: String
    public var blocks: [Block]
    public var children: [SectionNode]

    public init(id: String, level: Int, title: String, blocks: [Block] = [], children: [SectionNode] = []) {
        self.id = id
        self.level = level
        self.title = title
        self.blocks = blocks
        self.children = children
    }
}

public enum Block: Equatable, Sendable {
    case paragraph([InlineSpan])
    case list(ListBlock)
    case code(text: String, language: String? = nil)
    case table(TableBlock)
    case image(assetId: String, alt: String? = nil, width: Int? = nil, height: Int? = nil)
    case equation(text: String, latex: String? = nil, assetId: String? = nil)
    case unsupported(kind: String, altText: String? = nil, diagnosticId: String? = nil)
}

extension Block: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, spans, list, text, language, table, assetId, alt, width, height, latex, kind, altText, diagnosticId
    }

    private struct ListPayload: Codable { var list: ListBlock }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "paragraph":
            self = .paragraph(try c.decode([InlineSpan].self, forKey: .spans))
        case "list":
            self = .list(try c.decode(ListBlock.self, forKey: .list))
        case "code":
            self = .code(
                text: try c.decode(String.self, forKey: .text),
                language: try c.decodeIfPresent(String.self, forKey: .language)
            )
        case "table":
            self = .table(try c.decode(TableBlock.self, forKey: .table))
        case "image":
            self = .image(
                assetId: try c.decode(String.self, forKey: .assetId),
                alt: try c.decodeIfPresent(String.self, forKey: .alt),
                width: try c.decodeIfPresent(Int.self, forKey: .width),
                height: try c.decodeIfPresent(Int.self, forKey: .height)
            )
        case "equation":
            self = .equation(
                text: try c.decode(String.self, forKey: .text),
                latex: try c.decodeIfPresent(String.self, forKey: .latex),
                assetId: try c.decodeIfPresent(String.self, forKey: .assetId)
            )
        case "unsupported":
            self = .unsupported(
                kind: try c.decode(String.self, forKey: .kind),
                altText: try c.decodeIfPresent(String.self, forKey: .altText),
                diagnosticId: try c.decodeIfPresent(String.self, forKey: .diagnosticId)
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown block type \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .paragraph(let spans):
            try c.encode("paragraph", forKey: .type)
            try c.encode(spans, forKey: .spans)
        case .list(let list):
            try c.encode("list", forKey: .type)
            try c.encode(list, forKey: .list)
        case .code(let text, let language):
            try c.encode("code", forKey: .type)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(language, forKey: .language)
        case .table(let table):
            try c.encode("table", forKey: .type)
            try c.encode(table, forKey: .table)
        case .image(let assetId, let alt, let width, let height):
            try c.encode("image", forKey: .type)
            try c.encode(assetId, forKey: .assetId)
            try c.encodeIfPresent(alt, forKey: .alt)
            try c.encodeIfPresent(width, forKey: .width)
            try c.encodeIfPresent(height, forKey: .height)
        case .equation(let text, let latex, let assetId):
            try c.encode("equation", forKey: .type)
            try c.encode(text, forKey: .text)
            try c.encodeIfPresent(latex, forKey: .latex)
            try c.encodeIfPresent(assetId, forKey: .assetId)
        case .unsupported(let kind, let altText, let diagnosticId):
            try c.encode("unsupported", forKey: .type)
            try c.encode(kind, forKey: .kind)
            try c.encodeIfPresent(altText, forKey: .altText)
            try c.encodeIfPresent(diagnosticId, forKey: .diagnosticId)
        }
    }
}

public struct InlineSpan: Codable, Equatable, Sendable {
    public var text: String
    public var bold: Bool?
    public var italic: Bool?
    public var underline: Bool?
    public var strike: Bool?
    public var code: Bool?
    public var link: String?
    /// 1 — superscript, -1 — subscript.
    public var baseline: Int?
    public var footnoteId: String?

    public init(
        text: String,
        bold: Bool? = nil,
        italic: Bool? = nil,
        underline: Bool? = nil,
        strike: Bool? = nil,
        code: Bool? = nil,
        link: String? = nil,
        baseline: Int? = nil,
        footnoteId: String? = nil
    ) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.code = code
        self.link = link
        self.baseline = baseline
        self.footnoteId = footnoteId
    }

    public var isFormatted: Bool {
        bold == true || italic == true || underline == true || strike == true || code == true || link != nil || baseline != nil || footnoteId != nil
    }

    /// Returns a copy without formatting; used by merge logic.
    public func with(text newText: String) -> InlineSpan {
        var copy = self
        copy.text = newText
        return copy
    }

    public func sameStyle(as other: InlineSpan) -> Bool {
        bold == other.bold && italic == other.italic && underline == other.underline &&
        strike == other.strike && code == other.code && link == other.link &&
        baseline == other.baseline && footnoteId == other.footnoteId
    }
}

public struct ListItem: Codable, Equatable, Sendable {
    public var level: Int
    public var marker: String?
    public var spans: [InlineSpan]

    public init(level: Int, marker: String? = nil, spans: [InlineSpan]) {
        self.level = level
        self.marker = marker
        self.spans = spans
    }
}

public struct ListBlock: Codable, Equatable, Sendable {
    public var ordered: Bool
    public var items: [ListItem]

    public init(ordered: Bool = false, items: [ListItem]) {
        self.ordered = ordered
        self.items = items
    }
}

public struct TableCell: Codable, Equatable, Sendable {
    public var spans: [InlineSpan]
    public var colSpan: Int?
    public var rowSpan: Int?

    public init(spans: [InlineSpan] = [], colSpan: Int? = nil, rowSpan: Int? = nil) {
        self.spans = spans
        self.colSpan = colSpan
        self.rowSpan = rowSpan
    }

    public var plainText: String { spans.map(\.text).joined() }
}

public struct TableRow: Codable, Equatable, Sendable {
    public var cells: [TableCell]

    public init(cells: [TableCell]) {
        self.cells = cells
    }
}

public struct TableBlock: Codable, Equatable, Sendable {
    public var header: TableRow?
    public var rows: [TableRow]
    public var columnCount: Int

    public init(header: TableRow? = nil, rows: [TableRow], columnCount: Int) {
        self.header = header
        self.rows = rows
        self.columnCount = columnCount
    }
}

public struct Footnote: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

public enum DiagnosticSeverity: String, Codable, Equatable, Sendable {
    case info, warning, error
}

public struct Diagnostic: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var code: String
    public var severity: DiagnosticSeverity
    public var message: String
    public var location: String?
    public var recoverable: Bool

    public init(
        code: String,
        severity: DiagnosticSeverity,
        message: String,
        location: String? = nil,
        recoverable: Bool = true
    ) {
        self.id = "\(code)|\(location ?? "")|\(message)"
        self.code = code
        self.severity = severity
        self.message = message
        self.location = location
        self.recoverable = recoverable
    }
}

public struct AssetMeta: Codable, Equatable, Sendable {
    public var id: String
    public var sha256: String
    public var mime: String
    public var width: Int?
    public var height: Int?
    public var byteCount: Int
    public var fileName: String?

    public init(
        id: String,
        sha256: String,
        mime: String,
        width: Int? = nil,
        height: Int? = nil,
        byteCount: Int,
        fileName: String? = nil
    ) {
        self.id = id
        self.sha256 = sha256
        self.mime = mime
        self.width = width
        self.height = height
        self.byteCount = byteCount
        self.fileName = fileName
    }
}

public struct ParseStats: Codable, Equatable, Sendable {
    public var topicCount: Int = 0
    public var sectionCount: Int = 0
    public var subsectionCount: Int = 0
    public var tableCount: Int = 0
    public var tableRowCount: Int = 0
    public var tableCellCount: Int = 0
    public var codeBlockCount: Int = 0
    public var listItemCount: Int = 0
    public var paragraphCount: Int = 0
    public var inlineCodeRunCount: Int = 0
    public var inlineCodeParagraphCount: Int = 0
    public var inlineCodeTableCellCount: Int = 0
    public var listBulletCount: Int = 0
    public var listCircleCount: Int = 0
    public var emptyTableCellCount: Int = 0
    public var backtickCount: Int = 0
    public var pageBreakCount: Int = 0
    public var imageCount: Int = 0
    public var warningCount: Int = 0
    public var errorCount: Int = 0
    public var tocEntryCount: Int = 0

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case topicCount, sectionCount, subsectionCount, tableCount, tableRowCount, tableCellCount
        case codeBlockCount, listItemCount, paragraphCount, inlineCodeRunCount
        case inlineCodeParagraphCount, inlineCodeTableCellCount, listBulletCount, listCircleCount
        case emptyTableCellCount, backtickCount, pageBreakCount, imageCount, warningCount, errorCount, tocEntryCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        topicCount = try c.decodeIfPresent(Int.self, forKey: .topicCount) ?? 0
        sectionCount = try c.decodeIfPresent(Int.self, forKey: .sectionCount) ?? 0
        subsectionCount = try c.decodeIfPresent(Int.self, forKey: .subsectionCount) ?? 0
        tableCount = try c.decodeIfPresent(Int.self, forKey: .tableCount) ?? 0
        tableRowCount = try c.decodeIfPresent(Int.self, forKey: .tableRowCount) ?? 0
        tableCellCount = try c.decodeIfPresent(Int.self, forKey: .tableCellCount) ?? 0
        codeBlockCount = try c.decodeIfPresent(Int.self, forKey: .codeBlockCount) ?? 0
        listItemCount = try c.decodeIfPresent(Int.self, forKey: .listItemCount) ?? 0
        paragraphCount = try c.decodeIfPresent(Int.self, forKey: .paragraphCount) ?? 0
        inlineCodeRunCount = try c.decodeIfPresent(Int.self, forKey: .inlineCodeRunCount) ?? 0
        inlineCodeParagraphCount = try c.decodeIfPresent(Int.self, forKey: .inlineCodeParagraphCount) ?? 0
        inlineCodeTableCellCount = try c.decodeIfPresent(Int.self, forKey: .inlineCodeTableCellCount) ?? 0
        listBulletCount = try c.decodeIfPresent(Int.self, forKey: .listBulletCount) ?? 0
        listCircleCount = try c.decodeIfPresent(Int.self, forKey: .listCircleCount) ?? 0
        emptyTableCellCount = try c.decodeIfPresent(Int.self, forKey: .emptyTableCellCount) ?? 0
        backtickCount = try c.decodeIfPresent(Int.self, forKey: .backtickCount) ?? 0
        pageBreakCount = try c.decodeIfPresent(Int.self, forKey: .pageBreakCount) ?? 0
        imageCount = try c.decodeIfPresent(Int.self, forKey: .imageCount) ?? 0
        warningCount = try c.decodeIfPresent(Int.self, forKey: .warningCount) ?? 0
        errorCount = try c.decodeIfPresent(Int.self, forKey: .errorCount) ?? 0
        tocEntryCount = try c.decodeIfPresent(Int.self, forKey: .tocEntryCount) ?? 0
    }
}

public struct ParseResult: Sendable {
    public let document: NormalizedDocument
    public let diagnostics: [Diagnostic]
    public let stats: ParseStats
    public let sourceSHA256: String
    public let assetData: [String: Data]
    /// Версия парсера, которой создан результат (например, `md-2.0.0`).
    public let parserVersion: String
    /// Фактически определённый формат исходного файла (например, `pdf`, `markdown`).
    public let format: String?

    public init(
        document: NormalizedDocument,
        diagnostics: [Diagnostic],
        stats: ParseStats,
        sourceSHA256: String,
        assetData: [String: Data],
        parserVersion: String = ParserInfo.version,
        format: String? = nil
    ) {
        self.document = document
        self.diagnostics = diagnostics
        self.stats = stats
        self.sourceSHA256 = sourceSHA256
        self.assetData = assetData
        self.parserVersion = parserVersion
        self.format = format
    }
}

public enum ParserError: Error, LocalizedError, Equatable, Sendable {
    case invalidZip
    case notOOXML
    case encrypted
    case macroEnabled
    case limitExceeded(String)
    case missingMainPart
    case xmlMalformed(String)
    case emptyFile
    case cancelled
    case unsupportedFormat(String)
    case encodingUnsupported
    case corruptedContainer
    case pdfPasswordRequired
    case pdfWrongPassword
    case pdfNoTextLayer
    case ocrUnavailable
    case ocrFailed
    case ocrRequired
    case pdfCorrupted
    case pdfPermissionsRestricted
    case notEPUB
    case epubDRMProtected

    public var code: String {
        switch self {
        case .invalidZip: return "invalid_zip"
        case .notOOXML: return "not_ooxml"
        case .encrypted: return "encrypted"
        case .macroEnabled: return "macro_enabled"
        case .limitExceeded: return "limit_exceeded"
        case .missingMainPart: return "missing_main_part"
        case .xmlMalformed: return "xml_malformed"
        case .emptyFile: return "empty_file"
        case .cancelled: return "cancelled"
        case .unsupportedFormat: return "unsupported_format"
        case .encodingUnsupported: return "encoding_unsupported"
        case .corruptedContainer: return "corrupted_container"
        case .pdfPasswordRequired: return "pdf_password_required"
        case .pdfWrongPassword: return "pdf_wrong_password"
        case .pdfNoTextLayer: return "pdf_no_text_layer"
        case .ocrUnavailable: return "pdf_ocr_unavailable"
        case .ocrFailed: return "pdf_ocr_page_failed"
        case .ocrRequired: return "ocr_required"
        case .pdfCorrupted: return "pdf_corrupted"
        case .pdfPermissionsRestricted: return "pdf_permissions_restricted"
        case .notEPUB: return "not_epub"
        case .epubDRMProtected: return "epub_drm_protected"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalidZip: return EZL("Файл не является корректным ZIP-контейнером DOCX.")
        case .notOOXML: return EZL("Файл не содержит обязательных частей OOXML.")
        case .encrypted: return EZL("Зашифрованные документы не поддерживаются.")
        case .macroEnabled: return EZL("Документы с макросами отклонены из соображений безопасности.")
        case .limitExceeded(let what): return EZLF("Превышен лимит безопасности: %@.", EZL(what))
        case .missingMainPart: return EZL("В пакете не найден основной документ.")
        case .xmlMalformed(let what): return EZLF("Повреждён XML: %@.", EZL(what))
        case .emptyFile: return EZL("Файл пуст.")
        case .cancelled: return EZL("Импорт отменён.")
        case .unsupportedFormat(let hint): return hint.isEmpty ? EZL("Формат файла не поддерживается.") : hint
        case .encodingUnsupported: return EZL("Не удалось определить кодировку текста. Выберите кодировку вручную.")
        case .corruptedContainer: return EZL("Файл повреждён или имеет неверную структуру контейнера.")
        case .pdfPasswordRequired: return EZL("PDF защищён паролем. Введите пароль для импорта.")
        case .pdfWrongPassword: return EZL("Неверный пароль PDF.")
        case .pdfNoTextLayer: return EZL("В PDF не найден текстовый слой, а OCR не дал результата.")
        case .ocrUnavailable: return EZL("Распознавание текста на этом устройстве недоступно.")
        case .ocrFailed: return EZL("Не удалось распознать текст на изображении.")
        case .ocrRequired: return EZL("Для импорта изображения включите распознавание текста (OCR).")
        case .pdfCorrupted: return EZL("PDF повреждён или не читается. Пересохраните файл и повторите импорт.")
        case .pdfPermissionsRestricted: return EZL("Документ PDF запрещает извлечение текста. Подтвердите импорт, чтобы продолжить.")
        case .notEPUB: return EZL("Архив не является корректной книгой EPUB.")
        case .epubDRMProtected: return EZL("Книга EPUB защищена DRM и не может быть импортирована.")
        }
    }
}
