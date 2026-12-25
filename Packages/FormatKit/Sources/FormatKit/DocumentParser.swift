import Foundation
import EZSheetCore
import DocxKit

public final class DocumentParser: @unchecked Sendable {
    private let ocrEngine: any OCREngine

    public init(ocrEngine: any OCREngine = VisionOCREngine()) {
        self.ocrEngine = ocrEngine
    }

    public func detectFormat(url: URL, options: DocumentImportOptions = .default) throws -> DetectedFormat {
        try FormatDetector.detect(url: url, options: options)
    }

    public func parse(url: URL, options: DocumentImportOptions = .default) async throws -> ParseResult {
        try Task.checkCancellation()
        let detected = try FormatDetector.detect(url: url, options: options)
        var result: ParseResult
        switch detected.format {
        case .docx:
            result = try await parseDOCX(url: url, options: options)
        case .pdf:
            result = try await PDFParser(ocrEngine: ocrEngine).parse(url: url, options: options)
        case .doc:
            result = try DOCParser().parse(url: url, options: options)
        case .txt:
            result = try TextFormatParser().parseTXT(url: url, options: options)
        case .markdown:
            result = try MarkdownParser().parse(url: url, options: options)
        case .rtf:
            result = try RTFParser().parse(url: url, options: options)
        case .html:
            result = try HTMLParser().parse(url: url, options: options)
        case .odt:
            result = try ODTParser().parse(url: url, options: options)
        case .epub:
            result = try EPUBParser().parse(url: url, options: options)
        case .fb2:
            result = try FB2Parser().parse(url: url, options: options)
        case .image:
            result = try await ImageOCRImporter(ocrEngine: ocrEngine).parse(url: url, options: options)
        case .tex:
            result = try TeXParser().parse(url: url, options: options)
        case .texz:
            result = try TeXParser().parseTexz(url: url, options: options)
        }
        if !detected.extensionMatches {
            let diagnostic = Diagnostic(
                code: "format_extension_mismatch",
                severity: .warning,
                message: "Расширение файла «.\(detected.originalExtension)» не совпадает с фактическим форматом \(detected.descriptor.displayName). Файл обработан по содержимому.",
                location: "file",
                recoverable: true
            )
            result = appendingDiagnostic(diagnostic, to: result)
        }
        return result
    }

    private func parseDOCX(url: URL, options: DocumentImportOptions) async throws -> ParseResult {
        var docxOptions = DocxKit.ParseOptions.default
        docxOptions.h1AsTopics = options.h1AsTopics
        docxOptions.maxCompressedBytes = options.maxFileBytes
        docxOptions.maxUncompressedBytes = options.maxZipUncompressedBytes
        docxOptions.maxEntries = options.maxZipEntries
        docxOptions.maxCompressionRatio = options.maxZipCompressionRatio
        docxOptions.maxXMLBytes = options.maxXMLBytes
        docxOptions.maxXMLDepth = options.maxXMLDepth
        docxOptions.maxImageBytes = options.maxImageBytes
        docxOptions.maxImagePixels = options.maxImagePixels
        docxOptions.maxTotalImageBytes = options.maxTotalImageBytes
        let result = try await DocxParser().parse(url: url, options: docxOptions)
        return ParseResult(
            document: result.document,
            diagnostics: result.diagnostics,
            stats: result.stats,
            sourceSHA256: result.sourceSHA256,
            assetData: result.assetData,
            parserVersion: "docx-\(ParserInfo.version)",
            format: ImportFormat.docx.rawValue
        )
    }

    private func appendingDiagnostic(_ diagnostic: Diagnostic, to result: ParseResult) -> ParseResult {
        var document = result.document
        var diagnostics = result.diagnostics
        var stats = result.stats
        if !diagnostics.contains(where: { $0.id == diagnostic.id }) {
            diagnostics.append(diagnostic)
            if !document.diagnostics.contains(where: { $0.id == diagnostic.id }) {
                document.diagnostics.append(diagnostic)
            }
            if diagnostic.severity == .warning { stats.warningCount += 1 }
            if diagnostic.severity == .error { stats.errorCount += 1 }
        }
        return ParseResult(
            document: document,
            diagnostics: diagnostics,
            stats: stats,
            sourceSHA256: result.sourceSHA256,
            assetData: result.assetData,
            parserVersion: result.parserVersion,
            format: result.format
        )
    }
}
