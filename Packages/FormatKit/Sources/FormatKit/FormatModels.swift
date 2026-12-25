import Foundation
import EZSheetCore

public enum ImportSupportLevel: String, Codable, Sendable {
    case full
    case main
    case basic
    case text
    case ocrOnly

    public var title: String {
        switch self {
        case .full: return "Полная поддержка"
        case .main: return "Основная поддержка"
        case .basic: return "Базовая поддержка"
        case .text: return "Текстовый импорт"
        case .ocrOnly: return "Только OCR"
        }
    }
}

public enum ImportFormat: String, Codable, CaseIterable, Sendable {
    case docx
    case tex
    case texz
    case pdf
    case doc
    case txt
    case markdown
    case rtf
    case html
    case odt
    case epub
    case fb2
    case image

    public var descriptor: FormatDescriptor { FormatRegistry.descriptor(for: self) }
}

public struct FormatDescriptor: Codable, Equatable, Sendable {
    public let format: ImportFormat
    public let displayName: String
    public let extensions: [String]
    public let mimeTypes: [String]
    public let version: String
    public let supportLevel: ImportSupportLevel
    public let parserVersionPrefix: String
    public let limitations: String

    public var parserVersion: String { "\(parserVersionPrefix)-\(ParserInfo.version)" }
}

public enum FormatRegistry {
    public static let all: [FormatDescriptor] = [
        FormatDescriptor(
            format: .docx,
            displayName: "DOCX",
            extensions: ["docx"],
            mimeTypes: ["application/vnd.openxmlformats-officedocument.wordprocessingml.document"],
            version: "v1.0+",
            supportLevel: .full,
            parserVersionPrefix: "docx",
            limitations: "Сложные объекты сохраняются заглушками с предупреждениями."
        ),
        FormatDescriptor(
            format: .tex,
            displayName: "TeX",
            extensions: ["tex"],
            mimeTypes: ["application/x-tex", "text/x-tex"],
            version: "v1.2",
            supportLevel: .main,
            parserVersionPrefix: "tex",
            limitations: "Поддерживается безопасное подмножество без компиляции и внешних включений."
        ),
        FormatDescriptor(
            format: .texz,
            displayName: "TeX-проект (.texz)",
            extensions: ["texz"],
            mimeTypes: ["application/zip"],
            version: "v1.3",
            supportLevel: .main,
            parserVersionPrefix: "texz",
            limitations: "Только относительные пути внутри архива; внешние включения запрещены."
        ),
        FormatDescriptor(
            format: .pdf,
            displayName: "PDF",
            extensions: ["pdf"],
            mimeTypes: ["application/pdf"],
            version: "v2.0",
            supportLevel: .main,
            parserVersionPrefix: "pdf",
            limitations: "Вёрстка восстанавливается эвристикой; формулы — линейным текстом; активное содержимое игнорируется."
        ),
        FormatDescriptor(
            format: .doc,
            displayName: "Word 97–2003 (.doc)",
            extensions: ["doc"],
            mimeTypes: ["application/msword"],
            version: "v2.0",
            supportLevel: .basic,
            parserVersionPrefix: "doc",
            limitations: "Базовая поддержка: рекомендуется пересохранить документ в DOCX."
        ),
        FormatDescriptor(
            format: .txt,
            displayName: "Обычный текст (.txt)",
            extensions: ["txt", "text"],
            mimeTypes: ["text/plain"],
            version: "v2.0",
            supportLevel: .text,
            parserVersionPrefix: "txt",
            limitations: "Нет восстановления шрифтов и таблиц; Markdown-разметка не интерпретируется."
        ),
        FormatDescriptor(
            format: .markdown,
            displayName: "Markdown",
            extensions: ["md", "markdown", "mdown", "mkd"],
            mimeTypes: ["text/markdown", "text/x-markdown"],
            version: "v2.0",
            supportLevel: .basic,
            parserVersionPrefix: "md",
            limitations: "Поддерживается GFM-подмножество; внешние ресурсы не загружаются."
        ),
        FormatDescriptor(
            format: .rtf,
            displayName: "RTF",
            extensions: ["rtf"],
            mimeTypes: ["application/rtf", "text/rtf"],
            version: "v2.1",
            supportLevel: .basic,
            parserVersionPrefix: "rtf",
            limitations: "Изображения, поля объектов и сложные таблицы сохраняются заглушками."
        ),
        FormatDescriptor(
            format: .html,
            displayName: "HTML",
            extensions: ["html", "htm", "xhtml"],
            mimeTypes: ["text/html", "application/xhtml+xml"],
            version: "v2.1",
            supportLevel: .basic,
            parserVersionPrefix: "html",
            limitations: "Скрипты, стили, фреймы и внешние ресурсы не исполняются и не загружаются."
        ),
        FormatDescriptor(
            format: .odt,
            displayName: "OpenDocument Text (.odt)",
            extensions: ["odt"],
            mimeTypes: ["application/vnd.oasis.opendocument.text"],
            version: "v2.1",
            supportLevel: .basic,
            parserVersionPrefix: "odt",
            limitations: "Формулы MathML — fallback; макросы и шифрование отклоняются."
        ),
        FormatDescriptor(
            format: .epub,
            displayName: "EPUB",
            extensions: ["epub"],
            mimeTypes: ["application/epub+zip"],
            version: "v2.1",
            supportLevel: .basic,
            parserVersionPrefix: "epub",
            limitations: "DRM отклоняется; CSS, шрифты, скрипты и медиа игнорируются."
        ),
        FormatDescriptor(
            format: .fb2,
            displayName: "FictionBook (FB2)",
            extensions: ["fb2", "fb2.zip"],
            mimeTypes: ["application/x-fictionbook+xml", "application/x-fictionbook"],
            version: "v2.1",
            supportLevel: .basic,
            parserVersionPrefix: "fb2",
            limitations: "Сложные стили упрощаются; встроенные изображения извлекаются."
        ),
        FormatDescriptor(
            format: .image,
            displayName: "Изображение (OCR)",
            extensions: ["png", "jpg", "jpeg", "heic", "heif"],
            mimeTypes: ["image/png", "image/jpeg", "image/heic", "image/heif"],
            version: "v2.0",
            supportLevel: .ocrOnly,
            parserVersionPrefix: "ocr",
            limitations: "Формулы, код и таблицы не гарантируются; исходное изображение после импорта не хранится."
        )
    ]

    public static func descriptor(for format: ImportFormat) -> FormatDescriptor {
        all.first { $0.format == format }!
    }

    public static var supportedExtensions: [String] {
        all.flatMap(\.extensions)
    }

    public static var supportedFormatNames: String {
        all.map(\.displayName).joined(separator: ", ")
    }
}

public struct DetectedFormat: Equatable, Sendable {
    public let format: ImportFormat
    public let extensionMatches: Bool
    public let originalExtension: String
    public let actualExtension: String

    public var descriptor: FormatDescriptor { FormatRegistry.descriptor(for: format) }
}

public struct DocumentImportOptions: Sendable {
    public var h1AsTopics: Bool
    public var encoding: String.Encoding?
    public var ocrLanguages: [String]
    public var enableOCR: Bool
    public var pdfPassword: String?
    public var pageRange: ClosedRange<Int>?
    public var acceptRestrictedPermissions: Bool
    public var usePDFTextLayer: Bool

    public var maxFileBytes: Int
    public var maxTextBytes: Int
    public var maxCharacters: Int
    public var maxBlocks: Int
    public var maxImageBytes: Int
    public var maxTotalImageBytes: Int
    public var maxImagePixels: Int
    public var maxZipEntries: Int
    public var maxZipUncompressedBytes: Int
    public var maxZipCompressionRatio: Double
    public var maxXMLBytes: Int
    public var maxXMLDepth: Int
    public var maxPDFPages: Int
    public var maxDocCharacters: Int
    public var maxDocBlocks: Int
    public var maxNestingDepth: Int

    public init(
        h1AsTopics: Bool = true,
        encoding: String.Encoding? = nil,
        ocrLanguages: [String] = ["ru-RU", "en-US"],
        enableOCR: Bool = true,
        pdfPassword: String? = nil,
        pageRange: ClosedRange<Int>? = nil,
        acceptRestrictedPermissions: Bool = false,
        usePDFTextLayer: Bool = true,
        maxFileBytes: Int = 50 * 1024 * 1024,
        maxTextBytes: Int = 10 * 1024 * 1024,
        maxCharacters: Int = 1_000_000,
        maxBlocks: Int = 50_000,
        maxImageBytes: Int = 20 * 1024 * 1024,
        maxTotalImageBytes: Int = 100 * 1024 * 1024,
        maxImagePixels: Int = 4096,
        maxZipEntries: Int = 2_000,
        maxZipUncompressedBytes: Int = 200 * 1024 * 1024,
        maxZipCompressionRatio: Double = 100,
        maxXMLBytes: Int = 50 * 1024 * 1024,
        maxXMLDepth: Int = 256,
        maxPDFPages: Int = 2_000,
        maxDocCharacters: Int = 1_000_000,
        maxDocBlocks: Int = 50_000,
        maxNestingDepth: Int = 64
    ) {
        self.h1AsTopics = h1AsTopics
        self.encoding = encoding
        self.ocrLanguages = ocrLanguages
        self.enableOCR = enableOCR
        self.pdfPassword = pdfPassword
        self.pageRange = pageRange
        self.acceptRestrictedPermissions = acceptRestrictedPermissions
        self.usePDFTextLayer = usePDFTextLayer
        self.maxFileBytes = maxFileBytes
        self.maxTextBytes = maxTextBytes
        self.maxCharacters = maxCharacters
        self.maxBlocks = maxBlocks
        self.maxImageBytes = maxImageBytes
        self.maxTotalImageBytes = maxTotalImageBytes
        self.maxImagePixels = maxImagePixels
        self.maxZipEntries = maxZipEntries
        self.maxZipUncompressedBytes = maxZipUncompressedBytes
        self.maxZipCompressionRatio = maxZipCompressionRatio
        self.maxXMLBytes = maxXMLBytes
        self.maxXMLDepth = maxXMLDepth
        self.maxPDFPages = maxPDFPages
        self.maxDocCharacters = maxDocCharacters
        self.maxDocBlocks = maxDocBlocks
        self.maxNestingDepth = maxNestingDepth
    }

    public static let `default` = DocumentImportOptions()
}
