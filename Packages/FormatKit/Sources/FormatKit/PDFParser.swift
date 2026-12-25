import Foundation
import CoreGraphics
import EZSheetCore
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct PDFParser {
    let ocrEngine: any OCREngine

    private struct PageLine {
        var text: String
        var fontSize: CGFloat
        var bold: Bool
        var page: Int
    }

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
            throw ParserError.limitExceeded("размер PDF-файла")
        }
        guard data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else {
            throw ParserError.pdfCorrupted
        }
        #if canImport(PDFKit)
        guard let document = PDFDocument(data: data) else {
            throw ParserError.pdfCorrupted
        }
        if document.isLocked {
            guard let password = options.pdfPassword, !password.isEmpty else {
                throw ParserError.pdfPasswordRequired
            }
            guard document.unlock(withPassword: password) else {
                throw ParserError.pdfWrongPassword
            }
        }
        if document.isLocked { throw ParserError.pdfWrongPassword }
        let pageCount = document.pageCount
        if pageCount == 0 { throw ParserError.emptyFile }
        if pageCount > options.maxPDFPages {
            throw ParserError.limitExceeded("число страниц PDF (\(options.maxPDFPages))")
        }
        let diagnostics = FormatDiagnosticBag()
        if !document.allowsCopying {
            if !options.acceptRestrictedPermissions {
                throw ParserError.pdfPermissionsRestricted
            }
            diagnostics.add(
                "pdf_permissions_restricted",
                severity: .warning,
                message: "Документ PDF ограничивает извлечение текста. Импорт продолжен после подтверждения.",
                location: "document"
            )
        }
        if data.range(of: Data("/JavaScript".utf8)) != nil || data.range(of: Data("/JS".utf8)) != nil {
            diagnostics.add(
                "pdf_active_content_ignored",
                severity: .warning,
                message: "Активное содержимое PDF (JavaScript и действия) не исполняется.",
                location: "document"
            )
        }

        let selectedPages: [Int]
        if let range = options.pageRange {
            let lower = max(0, range.lowerBound - 1)
            let upper = min(pageCount - 1, range.upperBound - 1)
            guard lower <= upper else {
                throw ParserError.limitExceeded("диапазон страниц PDF")
            }
            selectedPages = Array(lower...upper)
        } else {
            selectedPages = Array(0..<pageCount)
        }

        var pageTexts: [(page: Int, text: String, lines: [PageLine], fontBody: CGFloat?)] = []
        var annotationsScanned = false
        var ocrPages = 0
        var skippedScans = 0
        var failedOCR = 0

        for pageIndex in selectedPages {
            try Task.checkCancellation()
            guard let page = document.page(at: pageIndex) else { continue }
            if !annotationsScanned {
                scanAnnotations(document: document, diagnostics: diagnostics)
                annotationsScanned = true
            }
            let pageNumber = pageIndex + 1
            let plainText = page.string ?? ""
            let normalized = FormatText.normalizeText(plainText, expandTabs: false)
            let significant = significantCharCount(normalized)
            let styled = styledLines(page: page, fallbackText: normalized, pageNumber: pageNumber)
            let bodySize = mostCommonFontSize(styled)

            var finalText = normalized
            var finalLines = styled
            if options.usePDFTextLayer && significant >= 20 {
                if significant < 80 {
                    diagnostics.add(
                        "pdf_page_uncertain",
                        severity: .warning,
                        message: "Страница \(pageNumber) содержит мало текста; использован текстовый слой.",
                        location: "page \(pageNumber)"
                    )
                }
            } else if options.usePDFTextLayer && significant >= 5 && significant < 20 && pageHasImages(page) {
                diagnostics.add(
                    "pdf_page_uncertain",
                    severity: .warning,
                    message: "Страница \(pageNumber) распознана как сомнительная.",
                    location: "page \(pageNumber)"
                )
            } else {
                // Scan / empty page handling.
                if !options.enableOCR {
                    if pageHasContent(page) {
                        skippedScans += 1
                        diagnostics.add(
                            "pdf_page_skipped_scan",
                            severity: .warning,
                            message: "Страница \(pageNumber) пропущена: включите OCR для распознавания сканов.",
                            location: "page \(pageNumber)"
                        )
                    } else if significant < 5 {
                        diagnostics.add(
                            "pdf_page_empty",
                            severity: .info,
                            message: "Страница \(pageNumber) пуста.",
                            location: "page \(pageNumber)"
                        )
                    }
                    if significant >= 5 {
                        // Very short text layer is still better than nothing.
                        finalText = normalized
                        finalLines = styled
                    } else {
                        pageTexts.append((pageNumber, "", [], nil))
                        continue
                    }
                } else {
                    ocrPages += 1
                    if ocrPages > 500 {
                        throw ParserError.limitExceeded("число страниц для OCR (500)")
                    }
                    guard let cgImage = renderPage(page: page, maxPixels: options.maxImagePixels) else {
                        failedOCR += 1
                        diagnostics.add("pdf_ocr_page_failed", severity: .warning, message: "Не удалось подготовить страницу \(pageNumber) для OCR.", location: "page \(pageNumber)")
                        pageTexts.append((pageNumber, "", [], nil))
                        continue
                    }
                    do {
                        let ocr = try await ocrEngine.recognize(image: cgImage, languages: options.ocrLanguages)
                        let ocrText = FormatText.normalizeText(ocr.text)
                        if OCRTextPostProcessor.isUsable(text: ocrText, averageConfidence: ocr.confidence) {
                            if ocr.confidence < 0.75 {
                                diagnostics.add(
                                    "pdf_ocr_low_confidence",
                                    severity: .warning,
                                    message: "Низкая уверенность OCR на странице \(pageNumber). Проверьте текст.",
                                    location: "page \(pageNumber)"
                                )
                            }
                            finalText = ocrText
                            finalLines = ocrText.components(separatedBy: "\n").map {
                                PageLine(text: $0, fontSize: 11, bold: false, page: pageNumber)
                            }
                        } else {
                            failedOCR += 1
                            diagnostics.add(
                                "pdf_ocr_page_failed",
                                severity: .warning,
                                message: "OCR не дал пригодного текста на странице \(pageNumber).",
                                location: "page \(pageNumber)"
                            )
                            pageTexts.append((pageNumber, "", [], nil))
                            continue
                        }
                    } catch is CancellationError {
                        throw ParserError.cancelled
                    } catch {
                        failedOCR += 1
                        diagnostics.add(
                            "pdf_ocr_page_failed",
                            severity: .warning,
                            message: "Ошибка OCR на странице \(pageNumber).",
                            location: "page \(pageNumber)"
                        )
                        pageTexts.append((pageNumber, "", [], nil))
                        continue
                    }
                    if significant >= 5 && finalText != normalized {
                        // Mixed page: keep text layer and do not replace it with OCR.
                        finalText = normalized
                        finalLines = styled
                    }
                }
            }
            pageTexts.append((pageNumber, finalText, finalLines, bodySize))
        }

        // Remove repeated headers/footers across pages.
        let filtered = removeRepeatedMargins(pageTexts, diagnostics: diagnostics)
        var rawParagraphs: [(page: Int, text: String, kind: LineKind)] = []
        for pageEntry in filtered {
            let items = classifyLines(pageEntry.lines, bodySize: pageEntry.fontBody)
            rawParagraphs.append(contentsOf: items)
        }
        let combinedText = pageTexts.map(\.text).joined(separator: "\n")
        if combinedText.trimmed.isEmpty || rawParagraphs.allSatisfy({ $0.text.trimmed.isEmpty }) {
            if failedOCR > 0 || skippedScans > 0 || ocrPages > 0 {
                throw ParserError.pdfNoTextLayer
            }
            throw ParserError.pdfNoTextLayer
        }

        let items = buildItems(from: rawParagraphs)
        if items.isEmpty { throw ParserError.pdfNoTextLayer }
        try checkCharacterAndBlockLimits(text: combinedText, items: items, options: options)

        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        var explicitTitle: String?
        var explicitSubtitle: String?
        if let attributes = document.documentAttributes {
            if let title = attributes[PDFDocumentAttribute.titleAttribute] as? String {
                let clean = FormatText.normalizeText(title).trimmed
                if !clean.isEmpty { explicitTitle = clean }
            }
            var subtitleParts: [String] = []
            if let author = attributes[PDFDocumentAttribute.authorAttribute] as? String {
                let clean = FormatText.normalizeText(author).trimmed
                if !clean.isEmpty { subtitleParts.append(clean) }
            }
            if let date = attributes[PDFDocumentAttribute.creationDateAttribute] as? Date {
                let formatter = DateFormatter()
                formatter.dateFormat = "dd.MM.yyyy"
                subtitleParts.append(formatter.string(from: date))
            }
            if !subtitleParts.isEmpty { explicitSubtitle = subtitleParts.joined(separator: " · ") }
        }

        if rawParagraphs.contains(where: { $0.kind == .heading }) {
            diagnostics.add(
                "pdf_structure_heuristic",
                severity: .info,
                message: "Заголовки PDF определены эвристически по размеру шрифта и шаблонам.",
                location: "structure"
            )
        }

        return finalizeImport(
            format: .pdf,
            parserVersion: FormatRegistry.descriptor(for: .pdf).parserVersion,
            items: items,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            explicitTitle: explicitTitle,
            explicitSubtitle: explicitSubtitle,
            footnotes: [],
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: data.sha256Hex,
            h1AsTopics: options.h1AsTopics
        )
        #else
        throw ParserError.pdfCorrupted
        #endif
    }

    private func significantCharCount(_ text: String) -> Int {
        text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
    }

    private func pageHasImages(_ page: Any) -> Bool {
        #if canImport(PDFKit)
        guard let pdfPage = page as? PDFPage else { return false }
        // PDFKit exposes annotations and attributed content; image XObjects are detected heuristically.
        return pdfPage.string?.trimmed.isEmpty ?? true
        #else
        return false
        #endif
    }

    private func pageHasContent(_ page: Any) -> Bool {
        #if canImport(PDFKit)
        guard let pdfPage = page as? PDFPage else { return false }
        return !(pdfPage.string?.trimmed.isEmpty ?? true) || pdfPage.pageRef != nil
        #else
        return false
        #endif
    }

    private func styledLines(page: Any, fallbackText: String, pageNumber: Int) -> [PageLine] {
        #if canImport(PDFKit)
        guard let pdfPage = page as? PDFPage else { return [] }
        if let attributed = pdfPage.attributedString, attributed.length > 0 {
            var lines: [PageLine] = []
            var current = ""
            var maxSize: CGFloat = 0
            var isBold = false
            attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attributes, range, _ in
                let fragment = (attributed.string as NSString).substring(with: range)
                var size: CGFloat = 0
                var bold = false
                if let font = attributes[.font] {
                    size = fontSize(of: font)
                    bold = isBoldFont(font)
                }
                let pieces = fragment.components(separatedBy: "\n")
                for (idx, piece) in pieces.enumerated() {
                    if idx > 0 {
                        lines.append(PageLine(text: current, fontSize: maxSize, bold: isBold, page: pageNumber))
                        current = ""
                        maxSize = 0
                        isBold = false
                    }
                    current += piece
                    maxSize = max(maxSize, size)
                    isBold = isBold || bold
                }
            }
            if !current.isEmpty {
                lines.append(PageLine(text: current, fontSize: maxSize, bold: isBold, page: pageNumber))
            }
            if !lines.isEmpty { return lines }
        }
        #endif
        return fallbackText.components(separatedBy: "\n").map {
            PageLine(text: $0, fontSize: 11, bold: false, page: pageNumber)
        }
    }

    #if canImport(PDFKit)
    private func fontSize(of font: Any) -> CGFloat {
        #if canImport(AppKit)
        if let f = font as? NSFont { return f.pointSize }
        #elseif canImport(UIKit)
        if let f = font as? UIFont { return f.pointSize }
        #endif
        return 0
    }

    private func isBoldFont(_ font: Any) -> Bool {
        #if canImport(AppKit)
        if let f = font as? NSFont {
            return NSFontManager.shared.traits(of: f).contains(.boldFontMask) || f.fontName.lowercased().contains("bold")
        }
        #elseif canImport(UIKit)
        if let f = font as? UIFont {
            return f.fontDescriptor.symbolicTraits.contains(.traitBold) || f.fontName.lowercased().contains("bold")
        }
        #endif
        return false
    }
    #endif

    private func mostCommonFontSize(_ lines: [PageLine]) -> CGFloat? {
        let sizes = lines.map { $0.fontSize }.filter { $0 > 0 }
        guard !sizes.isEmpty else { return nil }
        var counts: [Int: Int] = [:]
        for size in sizes {
            counts[Int((size * 2).rounded()), default: 0] += 1
        }
        guard let best = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        return CGFloat(best) / 2
    }

    private func removeRepeatedMargins(
        _ pages: [(page: Int, text: String, lines: [PageLine], fontBody: CGFloat?)],
        diagnostics: FormatDiagnosticBag
    ) -> [(page: Int, lines: [PageLine], fontBody: CGFloat?)] {
        guard pages.count >= 3 else {
            return pages.map { ($0.page, $0.lines, $0.fontBody) }
        }
        func normalizeMargin(_ text: String) -> String {
            let collapsed = text.trimmed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let lowered = collapsed.lowercased()
            return String(lowered.map { $0.isNumber ? "#" : $0 })
        }
        var topCounts: [String: Int] = [:]
        var bottomCounts: [String: Int] = [:]
        for entry in pages {
            let nonEmpty = entry.lines.filter { !$0.text.trimmed.isEmpty }
            guard nonEmpty.count >= 2 else { continue }
            topCounts[normalizeMargin(nonEmpty.first!.text), default: 0] += 1
            bottomCounts[normalizeMargin(nonEmpty.last!.text), default: 0] += 1
        }
        let threshold = max(3, Int((Double(pages.count) * 0.5).rounded(.up)))
        let repeatedTop = Set(topCounts.filter { $0.value >= threshold }.keys)
        let repeatedBottom = Set(bottomCounts.filter { $0.value >= threshold }.keys)
        var result: [(page: Int, lines: [PageLine], fontBody: CGFloat?)] = []
        var removedAny = false
        for entry in pages {
            var lines = entry.lines
            let nonEmptyIndices = lines.indices.filter { !lines[$0].text.trimmed.isEmpty }
            if nonEmptyIndices.count >= 2 {
                let firstIdx = nonEmptyIndices.first!
                let lastIdx = nonEmptyIndices.last!
                let firstNorm = normalizeMargin(lines[firstIdx].text)
                let lastNorm = normalizeMargin(lines[lastIdx].text)
                var remove = Set<Int>()
                if repeatedTop.contains(firstNorm) && lines[firstIdx].text.trimmed.count < 120 {
                    remove.insert(firstIdx)
                }
                if repeatedBottom.contains(lastNorm) && lines[lastIdx].text.trimmed.count < 120 {
                    remove.insert(lastIdx)
                }
                if !remove.isEmpty {
                    removedAny = true
                    lines = lines.enumerated().filter { !remove.contains($0.offset) }.map(\.element)
                }
            }
            result.append((entry.page, lines, entry.fontBody))
        }
        if removedAny {
            diagnostics.add(
                "pdf_header_footer_uncertain",
                severity: .info,
                message: "Повторяющиеся колонтитулы PDF исключены из текста.",
                location: "layout"
            )
        }
        return result
    }

    private enum LineKind: Equatable {
        case heading
        case listItem(marker: String, ordered: Bool, level: Int)
        case body
        case equation
        case empty
    }

    private static let examRegex = try! NSRegularExpression(
        pattern: #"^(Вопрос|Билет|Тема|Question|Глава|Раздел|Задача)\s*№?\s*(\d+)(.*)$"#,
        options: [.caseInsensitive]
    )
    private static let unorderedRegex = try! NSRegularExpression(
        pattern: #"^([ \u00A0]*)([•◦▪▫‣–—*\-])\s+(.+)$"#
    )
    private static let orderedRegex = try! NSRegularExpression(
        pattern: #"^([ \u00A0]*)(\d+[\.\)]|[а-яa-z][\.\)])\s+(.+)$"#,
        options: [.caseInsensitive]
    )
    private static let pageNumberRegex = try! NSRegularExpression(
        pattern: #"^(?:стр\.?\s*)?\d+(?:\s*/\s*\d+)?$|^page\s+\d+(?:\s+of\s+\d+)?$|^-\s*\d+\s*-$"#,
        options: [.caseInsensitive]
    )

    private func classifyLines(_ lines: [PageLine], bodySize: CGFloat?) -> [(page: Int, text: String, kind: LineKind)] {
        var result: [(page: Int, text: String, kind: LineKind)] = []
        for line in lines {
            let trimmed = line.text.trimmed
            if trimmed.isEmpty {
                result.append((line.page, "", .empty))
                continue
            }
            let ns = trimmed as NSString
            let range = NSRange(location: 0, length: ns.length)
            if Self.pageNumberRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
                continue
            }
            if Self.examRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
                result.append((line.page, trimmed, .heading))
                continue
            }
            if let bodySize, line.fontSize > 0, trimmed.count <= 120 {
                let ratio = line.fontSize / bodySize
                if ratio >= 1.2 {
                    result.append((line.page, trimmed, .heading))
                    continue
                }
            }
            if Self.unorderedRegex.firstMatch(in: trimmed, options: [], range: range) != nil ||
                Self.orderedRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
                result.append((line.page, line.text, .listItem(marker: "", ordered: false, level: 0)))
                continue
            }
            if isFormulaLine(trimmed) {
                result.append((line.page, trimmed, .equation))
                continue
            }
            result.append((line.page, trimmed, .body))
        }
        return result
    }

    private func isFormulaLine(_ text: String) -> Bool {
        guard text.count >= 4, text.count <= 200 else { return false }
        let mathSymbols = text.unicodeScalars.filter { "=+±×÷∑∫√∞≤≥≠≈→⇒∂∇".unicodeScalars.contains($0) }.count
        if mathSymbols >= 3 { return true }
        let hasFraction = text.contains("/") && text.unicodeScalars.filter { "=+−-".unicodeScalars.contains($0) }.count >= 2
        return hasFraction
    }

    private func buildItems(from raw: [(page: Int, text: String, kind: LineKind)]) -> [ContentItem] {
        var items: [ContentItem] = []
        var paragraph = ""
        var paragraphPage = 0
        let unorderedRegex = Self.unorderedRegex
        let orderedRegex = Self.orderedRegex

        func flushParagraph() {
            let clean = paragraph.trimmed
            paragraph = ""
            guard !clean.isEmpty else { return }
            items.append(.block(.paragraph([InlineSpan.plain(clean)])))
        }

        func listInfo(_ line: String) -> (level: Int, marker: String, ordered: Bool, text: String)? {
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let m = unorderedRegex.firstMatch(in: line, options: [], range: range) {
                let indent = ns.substring(with: m.range(at: 1))
                let marker = ns.substring(with: m.range(at: 2))
                let body = ns.substring(with: m.range(at: 3))
                let level = min(6, max(0, indent.count / 2))
                return (level, level == 0 ? "•" : "◦", false, body.trimmed)
            }
            if let m = orderedRegex.firstMatch(in: line, options: [], range: range) {
                let indent = ns.substring(with: m.range(at: 1))
                let marker = ns.substring(with: m.range(at: 2))
                let body = ns.substring(with: m.range(at: 3))
                let level = min(6, max(0, indent.count / 2))
                return (level, marker, true, body.trimmed)
            }
            return nil
        }

        for entry in raw {
            switch entry.kind {
            case .empty:
                flushParagraph()
            case .heading:
                flushParagraph()
                items.append(.heading(level: 1, text: entry.text))
            case .equation:
                flushParagraph()
                items.append(.block(.equation(text: entry.text, latex: nil)))
            case .listItem:
                flushParagraph()
                if let info = listInfo(entry.text) {
                    items.append(.listItem(ListItem(level: info.level, marker: info.ordered ? nil : info.marker, spans: [InlineSpan.plain(info.text)]), ordered: info.ordered))
                } else {
                    items.append(.block(.paragraph([InlineSpan.plain(entry.text)])))
                }
            case .body:
                if let info = listInfo(entry.text) {
                    flushParagraph()
                    items.append(.listItem(ListItem(level: info.level, marker: info.ordered ? nil : info.marker, spans: [InlineSpan.plain(info.text)]), ordered: info.ordered))
                    continue
                }
                let previous = paragraph.trimmed
                if previous.isEmpty {
                    paragraph = entry.text
                    paragraphPage = entry.page
                } else {
                    let lastChar = previous.last ?? " "
                    let endsSentence = ".!?…:;".contains(lastChar)
                    let startsLower = entry.text.first?.isLowercase ?? false
                    let previousEndsHyphen = previous.hasSuffix("-") || previous.hasSuffix("‐")
                    if previousEndsHyphen, let first = entry.text.first, first.isLetter {
                        paragraph.removeLast()
                        paragraph += entry.text
                    } else if !endsSentence && (startsLower || !previous.hasSuffix(".")) && entry.text.count < 160 && paragraph.count < 900 {
                        paragraph += " " + entry.text
                    } else {
                        flushParagraph()
                        paragraph = entry.text
                        paragraphPage = entry.page
                    }
                }
            }
        }
        flushParagraph()
        if items.contains(where: { if case .block(.equation) = $0 { return true } else { return false } }) {
            // Diagnostic is generated by finalize step; equation blocks remain linear text.
        }
        return items
    }

    private func scanAnnotations(document: Any, diagnostics: FormatDiagnosticBag) {
        #if canImport(PDFKit)
        guard let pdf = document as? PDFDocument else { return }
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            for annotation in page.annotations {
                let type = annotation.type ?? ""
                let lowerType = type.lowercased()
                if lowerType.contains("widget") {
                    diagnostics.add("pdf_form_ignored", severity: .warning, message: "Поля форм PDF не импортируются.", location: "page \(index + 1)")
                } else if lowerType.contains("fileattachment") {
                    diagnostics.add("pdf_attachment_ignored", severity: .warning, message: "Вложения PDF игнорируются.", location: "page \(index + 1)")
                } else if lowerType.contains("screen") || lowerType.contains("movie") || lowerType.contains("sound") || lowerType.contains("richmedia") {
                    diagnostics.add("pdf_active_content_ignored", severity: .warning, message: "Активные аннотации PDF игнорируются.", location: "page \(index + 1)")
                } else if let url = annotation.url {
                    let scheme = url.scheme?.lowercased() ?? ""
                    if !["http", "https", "mailto"].contains(scheme) {
                        diagnostics.add("pdf_link_unsupported", severity: .warning, message: "Ссылка с неподдерживаемой схемой оставлена текстом.", location: "page \(index + 1)")
                    }
                }
            }
        }
        #endif
    }

    private func renderPage(page: Any, maxPixels: Int) -> CGImage? {
        #if canImport(PDFKit)
        guard let pdfPage = page as? PDFPage else { return nil }
        if let cgPage = pdfPage.pageRef {
            let box = cgPage.getBoxRect(.cropBox)
            let rotation = cgPage.rotationAngle
            let rotated = rotation == 90 || rotation == 270
            let displayWidth = rotated ? box.height : box.width
            let displayHeight = rotated ? box.width : box.height
            guard displayWidth > 0, displayHeight > 0 else { return nil }
            let scale = min(1.0, CGFloat(maxPixels) / max(displayWidth, displayHeight))
            let width = max(1, Int((displayWidth * scale).rounded()))
            let height = max(1, Int((displayHeight * scale).rounded()))
            guard let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let target = CGRect(x: 0, y: 0, width: width, height: height)
            let transform = cgPage.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true)
            ctx.concatenate(transform)
            ctx.drawPDFPage(cgPage)
            return ctx.makeImage()
        }
        let bounds = pdfPage.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(1.0, CGFloat(maxPixels) / max(bounds.width, bounds.height))
        let width = max(1, Int((bounds.width * scale).rounded()))
        let height = max(1, Int((bounds.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        pdfPage.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
        #else
        return nil
        #endif
    }
}
