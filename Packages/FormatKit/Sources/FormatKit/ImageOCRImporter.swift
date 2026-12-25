import Foundation
import CoreGraphics
import EZSheetCore

struct ImageOCRImporter {
    let ocrEngine: any OCREngine

    func parse(url: URL, options: DocumentImportOptions) async throws -> ParseResult {
        try Task.checkCancellation()
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw ParserError.corruptedContainer
        }
        if data.isEmpty { throw ParserError.emptyFile }
        if data.count > options.maxFileBytes {
            throw ParserError.limitExceeded("размер изображения")
        }
        let image: CGImage
        do {
            image = try OCRImageLoader.loadCGImage(data: data, maxPixels: options.maxImagePixels)
        } catch let error as ParserError {
            if error == .limitExceeded("глубина") { throw error }
            throw ParserError.corruptedContainer
        }
        if !options.enableOCR {
            throw ParserError.ocrRequired
        }
        let diagnostics = FormatDiagnosticBag()
        let ocr: OCRPageResult
        do {
            ocr = try await ocrEngine.recognize(image: image, languages: options.ocrLanguages)
        } catch is CancellationError {
            throw ParserError.cancelled
        } catch let error as ParserError {
            throw error
        } catch {
            throw ParserError.ocrFailed
        }
        try Task.checkCancellation()
        if !OCRTextPostProcessor.isUsable(text: ocr.text, averageConfidence: ocr.confidence) {
            throw ParserError.ocrFailed
        }
        if ocr.confidence < 0.75 {
            diagnostics.add(
                "pdf_ocr_low_confidence",
                severity: .warning,
                message: "Низкая уверенность распознавания изображения. Проверьте текст после импорта.",
                location: url.lastPathComponent
            )
        }
        let text = FormatText.normalizeText(ocr.text)
        var items = try TextFormatParser().parsePlainText(text, options: options, diagnostics: diagnostics, interpretMarkdown: false)
        if items.isEmpty { throw ParserError.ocrFailed }
        try checkCharacterAndBlockLimits(text: text, items: items, options: options)
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        let fallback = url.deletingPathExtension().lastPathComponent
        return finalizeImport(
            format: .image,
            parserVersion: FormatRegistry.descriptor(for: .image).parserVersion,
            items: items,
            fallbackTitle: fallback.isEmpty ? "Скан" : fallback,
            footnotes: [],
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: data.sha256Hex,
            h1AsTopics: options.h1AsTopics
        )
    }
}
